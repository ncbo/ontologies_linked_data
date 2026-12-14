require_relative '../test_case'

# goo_attrs_to_load expands embedded attributes (hypermedia `embed`) into a
# nested load list for the embedded model. A request such as
# `include=subscription` must load the embedded subscriptions' own fields, not
# the caller's attribute names (ontoportal-lirmm/ontologies_api#108).
class TestEmbeddedAttrsToLoad < LinkedData::TestCase
  USER = LinkedData::Models::User
  SUBSCRIPTION = LinkedData::Models::Users::Subscription
  SUBMISSION = LinkedData::Models::OntologySubmission
  CONTACT = LinkedData::Models::Contact
  ONTOLOGY = LinkedData::Models::Ontology
  CLASS = LinkedData::Models::Class

  def self.before_suite
    @@ont = LinkedData::SampleData::Ontology
              .create_ontologies_and_submissions(ont_count: 1, submission_count: 1)[2].first
    @@sub = @@ont.latest_submission(status: :any)

    suffix = SecureRandom.hex(4)
    @@user = USER.new(username: "embed_attrs_#{suffix}", email: "embed_attrs_#{suffix}@example.org",
                      password: 'password')
    @@user.save
    @@subscription = SUBSCRIPTION.new(
      ontology: @@ont,
      notification_type: LinkedData::Models::Users::NotificationType.find('ALL').first
    )
    @@subscription.save
    @@user.subscription = [@@subscription]
    @@user.save
  end

  def self.after_suite
    @@user&.delete
    @@subscription&.delete
    LinkedData::SampleData::Ontology.delete_ontologies_and_submissions
  end

  def nested(attrs, key)
    hash = attrs.find { |a| a.is_a?(Hash) && a.key?(key) }
    assert hash, "#{key} is not loaded as an embedded attribute: #{attrs.inspect}"
    hash[key]
  end

  def test_user_subscription_loads_subscription_fields
    sub_attrs = nested(USER.goo_attrs_to_load([:subscription]), :subscription)
    assert_includes sub_attrs, :ontology
    assert_includes sub_attrs, { notification_type: [:type] }
    refute_includes sub_attrs, :subscription
  end

  def test_submission_contact_loads_contact_fields
    contact_attrs = nested(SUBMISSION.goo_attrs_to_load([:contact]), :contact)
    assert_includes contact_attrs, :name
    assert_includes contact_attrs, :email
    refute_includes contact_attrs, :contact
  end

  def test_each_embedded_model_gets_its_own_attributes
    attrs = SUBMISSION.goo_attrs_to_load(%i[contact ontology submissionId])
    assert_equal CONTACT.goo_attrs_to_load, nested(attrs, :contact)
    assert_equal ONTOLOGY.goo_attrs_to_load, nested(attrs, :ontology)
    assert_includes attrs, :submissionId
  end

  def test_caller_attribute_list_is_not_modified
    requested = %i[contact ontology]
    SUBMISSION.goo_attrs_to_load(requested)
    assert_equal %i[contact ontology], requested
  end

  def test_all_loads_all_attributes_of_embedded_models
    attrs = SUBMISSION.goo_attrs_to_load([:all])
    assert_equal CONTACT.goo_attrs_to_load([:all], 1), nested(attrs, :contact)
    assert_equal ONTOLOGY.goo_attrs_to_load([:all], 1), nested(attrs, :ontology)
  end

  # A class embeds other classes, which the serializer renders with the
  # caller's `include` list, so they still load the requested attributes.
  def test_same_model_embed_keeps_requested_attributes
    children_attrs = nested(CLASS.goo_attrs_to_load(%i[prefLabel children properties]), :children)
    assert_includes children_attrs, :prefLabel
    refute_includes children_attrs, :properties
  end

  def test_submission_serialized_with_include_contact_has_contact_fields
    loaded = SUBMISSION.find(@@sub.id).include(SUBMISSION.goo_attrs_to_load([:contact])).first
    json = MultiJson.load(LinkedData::Serializers.serialize(loaded, :json, only: [:contact]))
    contact = json['contact'].first
    assert_equal 'Sheila', contact['name'], json['contact'].inspect
    assert_equal 'sheila@example.org', contact['email'], json['contact'].inspect
  end

  def test_user_serialized_with_include_subscription_has_subscription_fields
    loaded = USER.find(@@user.id).include(USER.goo_attrs_to_load([:subscription])).first
    json = MultiJson.load(LinkedData::Serializers.serialize(loaded, :json, only: [:subscription]))
    subscription = json['subscription'].first
    assert_equal @@ont.id.to_s, subscription['ontology'], json['subscription'].inspect
    assert_equal 'ALL', subscription['notification_type'], json['subscription'].inspect
  end
end
