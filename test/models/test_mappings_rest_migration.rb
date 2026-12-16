require_relative '../test_case'

# LinkedData::Mappings.migrate_rest_mappings builds the REST mapping triples
# that go into a new submission's graph, one per class of that ontology found
# in the RestBackupMapping records.
class TestMappingsRestMigration < LinkedData::TestCase
  REST_PREDICATE = 'http://data.bioontology.org/metadata/def/mappingRest'.freeze

  def self.before_suite
    LinkedData::Models::RestBackupMapping.where.all.each(&:delete)
  end

  def setup
    @user = LinkedData::Models::User.find('rest_migration_user').include(:username).first
    @user ||= LinkedData::Models::User.new(username: 'rest_migration_user',
                                           email: 'rest_migration_user@example.org',
                                           password: 'a_password').save
  end

  def teardown
    LinkedData::Models::RestBackupMapping.where.all.each(&:delete)
  end

  def test_no_rest_mappings
    assert_equal [], LinkedData::Mappings.migrate_rest_mappings('TST')
  end

  def test_mapping_to_another_ontology_yields_only_own_class
    m = backup_mapping('urn:TST:http://example.org/tst/A', 'urn:OTHER:http://example.org/other/A')

    assert_equal [triple('http://example.org/tst/A', m)], migrate('TST')
    assert_equal [triple('http://example.org/other/A', m)], migrate('OTHER')
  end

  def test_both_classes_in_the_same_ontology
    m = backup_mapping('urn:TST:http://example.org/tst/A', 'urn:TST:http://example.org/tst/B')

    assert_equal [triple('http://example.org/tst/A', m), triple('http://example.org/tst/B', m)].sort,
                 migrate('TST')
  end

  # An acronym that is a prefix of another (NCI and NCIT, ICD10 and ICD10CM)
  # must not pick up the other ontology's classes.
  def test_acronym_prefix_of_another_does_not_leak
    own = backup_mapping('urn:TST:http://example.org/tst/A', 'urn:OTHER:http://example.org/other/A')
    plus = backup_mapping('urn:TST-PLUS:http://example.org/plus/A', 'urn:OTHER:http://example.org/other/B')
    underscore = backup_mapping('urn:TST_X:http://example.org/x/A', 'urn:TSTX:http://example.org/tstx/A')

    assert_equal [triple('http://example.org/tst/A', own)], migrate('TST')
    assert_equal [triple('http://example.org/plus/A', plus)], migrate('TST-PLUS')
    assert_equal [triple('http://example.org/x/A', underscore)], migrate('TST_X')
    assert_equal [triple('http://example.org/tstx/A', underscore)], migrate('TSTX')
  end

  # Acronyms are upper case; a lower-case acronym is a different string.
  def test_acronym_match_is_case_sensitive
    backup_mapping('urn:tst:http://example.org/lower/A', 'urn:OTHER:http://example.org/other/A')

    assert_equal [], migrate('TST')
  end

  # Class IRIs contain colons; everything after "urn:<ACR>:" is the class id.
  def test_class_id_with_colons_and_urn_class
    m = backup_mapping('urn:TST:urn:uuid:1234:5678', 'urn:OTHER:http://example.org/other/A')

    assert_equal [triple('urn:uuid:1234:5678', m)], migrate('TST')
  end

  def test_only_the_ontology_mappings_among_many
    mine = (1..8).map do |i|
      backup_mapping("urn:TST:http://example.org/tst/#{i}", "urn:OTHER#{i % 3}:http://example.org/other/#{i}")
    end
    (1..8).each do |i|
      backup_mapping("urn:OTHER#{i % 3}:http://example.org/o/#{i}", "urn:TST-#{i}:http://example.org/x/#{i}")
    end

    expected = mine.each_with_index.map { |m, i| triple("http://example.org/tst/#{i + 1}", m) }.sort
    assert_equal expected, migrate('TST')
  end

  # Missing-label generation runs page by page over the classes; the REST
  # mapping triples belong to the whole ontology and go in once.
  def test_missing_labels_adds_rest_mappings_once_per_submission
    m = backup_mapping('urn:TST:http://example.org/tst/A', 'urn:OTHER:http://example.org/other/A')
    graph = RDF::URI.new('http://data.bioontology.org/ontologies/TST/submissions/1')
    ontology = Struct.new(:acronym).new('TST')
    submission = Struct.new(:id, :ontology).new(graph, ontology)
    operation = LinkedData::Services::GenerateMissingLabels.new(submission)
    artifacts = { fsave: StringIO.new, fsave_mappings: StringIO.new }
    logger = Logger.new(StringIO.new)

    (1..3).each do |page|
      artifacts[:label_triples] = []
      artifacts[:mapping_triples] = []
      operation.send(:generate_missing_labels_post_page, artifacts, logger, nil, [], page)
    end

    assert_equal [triple('http://example.org/tst/A', m)], artifacts[:fsave_mappings].string.lines.map(&:strip)
    count = Goo.sparql_query_client.query(
      "SELECT (COUNT(*) AS ?c) WHERE { GRAPH <#{graph}> { ?s <#{REST_PREDICATE}> <#{m.id}> } }"
    ).first[:c].to_i
    assert_equal 1, count
  ensure
    Goo.sparql_data_client.delete_graph(graph) if graph
  end

  private

  def migrate(acronym)
    LinkedData::Mappings.migrate_rest_mappings(acronym).map(&:strip).sort
  end

  def triple(class_id, mapping)
    "<#{class_id}> <#{REST_PREDICATE}> <#{mapping.id}> ."
  end

  def backup_mapping(*urns)
    process = LinkedData::Models::MappingProcess.new
    process.name = 'rest migration test'
    process.relation = RDF::URI.new('http://www.w3.org/2004/02/skos/core#exactMatch')
    process.creator = @user
    process.save

    mapping = LinkedData::Models::RestBackupMapping.new
    mapping.uuid = UUID.new.generate
    mapping.process = process
    mapping.class_urns = urns.map { |u| RDF::URI.new(u) }
    mapping.save
    mapping
  end
end
