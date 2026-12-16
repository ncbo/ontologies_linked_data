require_relative '../test_case'

# Invariants of config/schemes/ontology_submission.yml: /submission_metadata
# serves it as-is, the UI builds its selects from enforcedValues (option value =
# key) and metadata extraction reads ontology headers through metadataMappings.
# Ported from agroportal/ontologies_linked_data#292.
class TestOntologySubmissionScheme < LinkedData::TestCase

  SUBMISSION = LinkedData::Models::OntologySubmission
  OBJECT_PROPERTIES = 'object description properties'.freeze
  CURIE = /\A(?<prefix>\w+):(?<local>\w+)\z/

  # The UI posts enforcedValues keys verbatim
  # e.g. "http://purl.org/dc/terms/created " is posted with its trailing space
  def test_enforced_iris_trimmed
    padded = SUBMISSION.attributes(:all).flat_map do |attr|
      enforced_iris(attr).reject { |iri| iri == iri.strip }.map { |iri| "#{attr}: #{iri.inspect}" }
    end

    assert_empty padded
  end

  # A posted key must pass the attribute's :uri validator, otherwise picking it
  # in the UI fails the whole submission update
  def test_enforced_iris_valid_for_uri_attributes
    invalid = SUBMISSION.attributes(:all).select { |attr| uri_attribute?(attr) }.flat_map do |attr|
      enforced_iris(attr).reject { |iri| RDF::URI.new(iri).valid? }.map { |iri| "#{attr}: #{iri.inspect}" }
    end

    assert_empty invalid
  end

  # Each object description property is read from its own MOD term
  # e.g. createdProperty <- mod:createdProperty
  def test_object_props_mappings
    object_properties.each do |attr|
      assert_equal ["mod:#{attr}"], SUBMISSION.attribute_settings(attr)[:metadataMappings], attr
    end
  end

  # A CURIE label must expand to its IRI
  # e.g. "dcterms:modified" => http://purl.org/dc/terms/modified
  def test_object_props_labels
    wrong = object_properties.flat_map do |attr|
      enforced_values(attr).filter_map do |iri, label|
        expanded = expand(label)
        next if expanded == iri.to_s.strip

        "#{attr}: #{label} => #{iri}"
      end
    end

    assert_empty wrong
  end

  # DC Elements 1.1 has no created/modified terms, DC Terms has
  def test_date_props_defaults
    assert_equal Goo.vocabulary(:dcterms)[:created], SUBMISSION.default(:createdProperty).call(nil)
    assert_equal Goo.vocabulary(:dcterms)[:modified], SUBMISSION.default(:modifiedProperty).call(nil)
  end

  private

  def object_properties
    SUBMISSION.attributes(:all).select { |attr| SUBMISSION.attribute_settings(attr)[:display] == OBJECT_PROPERTIES }
  end

  def uri_attribute?(attr)
    Array(SUBMISSION.attribute_settings(attr)[:enforce]).include?(:uri)
  end

  def enforced_values(attr)
    values = SUBMISSION.attribute_settings(attr)[:enforcedValues]
    values.is_a?(Hash) ? values : {}
  end

  def enforced_iris(attr)
    enforced_values(attr).keys.map(&:to_s)
  end

  # "dcterms:created" => "http://purl.org/dc/terms/created", nil if not a known CURIE
  def expand(label)
    match = CURIE.match(label.to_s)
    return nil if match.nil?

    vocabulary = Goo.vocabulary(match[:prefix].to_sym)
    return nil if vocabulary.nil?

    vocabulary[match[:local]].to_s
  end
end
