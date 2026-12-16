require_relative "../test_case"

# Deleting an ontology must not leave triples that point at the ontology or at
# records removed along with it.
class TestOntologyDelete < LinkedData::TestCase

  RELATION_TYPE = RDF::IRI.new("http://www.w3.org/2004/02/skos/core#exactMatch")
  TARGET_CLASS = RDF::IRI.new("http://bioontology.org/ontologies/BiomedicalResourceOntology.owl#Image_Algorithm")

  def setup
    LinkedData::SampleData::Ontology.delete_ontologies_and_submissions
    _, _, onts = create_ontologies_and_submissions(
      ont_count: 2, submission_count: 1, process_submission: true,
      process_options: { process_rdf: true, extract_metadata: false }
    )
    @deleted, @kept = onts
    @user = LinkedData::Models::User.new(username: "ont_delete_user_#{SecureRandom.hex(4)}",
                                         email: "ont_delete@example.org", password: "password").save
  end

  def teardown
    LinkedData::SampleData::Ontology.delete_ontologies_and_submissions
    @user&.delete
    super
  end

  def test_delete_removes_user_subscription_links
    gone = subscription(@deleted)
    stays = subscription(@kept)
    @user.subscription = [gone, stays]
    @user.save

    fresh(@deleted).delete

    user = LinkedData::Models::User.find(@user.id).include(subscription: [:ontology]).first
    assert_equal [stays.id], user.subscription.map(&:id)
    refute_nil user.subscription.first.ontology
    assert_empty referrers(gone.id)
  end

  def test_ontology_admin_can_delete_despite_other_users_links
    @user.subscription = [subscription(@deleted)]
    @user.customOntology = [@deleted]
    @user.save
    ont = fresh(@deleted)
    ont.bring(:administeredBy)
    admin = ont.administeredBy.first
    admin.bring(:role)
    refute admin.admin?, "the deleting user must not be a site admin"

    LinkedData.settings.enable_security = true
    Thread.current[:remote_user] = admin
    ont.delete

    user = LinkedData::Models::User.find(@user.id).include(:subscription, :customOntology).first
    assert_empty user.subscription
    assert_empty user.customOntology
  ensure
    LinkedData.settings.enable_security = false
    Thread.current[:remote_user] = nil
  end

  def test_delete_removes_custom_ontology_links
    @user.customOntology = [@deleted, @kept]
    @user.save

    fresh(@deleted).delete

    user = LinkedData::Models::User.find(@user.id).include(:customOntology).first
    assert_equal [@kept.id], user.customOntology.map(&:id)
  end

  def test_delete_removes_slice_membership
    slice = LinkedData::Models::Slice.new(acronym: "delslice", name: "Delete slice",
                                          ontologies: [@deleted, @kept]).save
    sole = LinkedData::Models::Slice.new(acronym: "delsole", name: "Sole slice", ontologies: [@deleted]).save

    fresh(@deleted).delete

    slice = LinkedData::Models::Slice.find(slice.id).include(:ontologies).first
    assert_equal [@kept.id], slice.ontologies.map(&:id)
    refute sole.exist?, "a slice left with no ontologies is deleted"
  ensure
    %w[delslice delsole].each { |a| LinkedData::Models::Slice.find(a).first&.delete }
  end

  def test_delete_removes_provisional_relations
    own_pc = provisional_class(@deleted)
    own_rel = relation(own_pc, @kept)
    other_pc = provisional_class(@kept)
    incoming_rel = relation(other_pc, @deleted)

    fresh(@deleted).delete

    refute own_pc.exist?
    refute own_rel.exist?, "relations of the deleted ontology's provisional classes must go"
    refute incoming_rel.exist?, "relations targeting the deleted ontology must go"
    assert other_pc.exist?
  ensure
    [own_rel, incoming_rel, own_pc, other_pc].compact.each { |r| r.delete if r.exist? }
  end

  def test_delete_leaves_no_triples_pointing_at_ontology
    @user.customOntology = [@deleted]
    @user.subscription = [subscription(@deleted)]
    @user.save
    project = LinkedData::Models::Project.new(creator: [@user], created: DateTime.now, name: "Delete project",
                                              homePage: RDF::IRI.new("http://example.org"), acronym: "DELPROJ",
                                              description: "d", ontologyUsed: [@deleted, @kept]).save

    fresh(@deleted).delete

    assert_empty referrers(@deleted.id)
  ensure
    project&.delete
  end

  private

  def fresh(ont)
    LinkedData::Models::Ontology.find(ont.id).first
  end

  def subscription(ont)
    LinkedData::Models::Users::Subscription.new(
      ontology: ont, notification_type: LinkedData::Models::Users::NotificationType.find("ALL").first
    ).save
  end

  def provisional_class(ont)
    LinkedData::Models::ProvisionalClass.new(label: "PC #{SecureRandom.hex(3)}", creator: @user, ontology: ont).save
  end

  def relation(pc, target_ont)
    LinkedData::Models::ProvisionalRelation.new(creator: @user, source: pc, relationType: RELATION_TYPE,
                                                targetClassId: TARGET_CLASS, targetClassOntology: target_ont).save
  end

  # Every (subject, predicate) in the store whose object is the given resource.
  def referrers(id)
    q = "SELECT ?s ?p WHERE { GRAPH ?g { ?s ?p <#{id}> } }"
    Goo.sparql_query_client.query(q).map { |sol| [sol[:s].to_s, sol[:p].to_s] }
  end
end
