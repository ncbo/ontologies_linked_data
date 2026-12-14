require_relative './test_ontology_common'
require 'fileutils'

# Class#tree loads at most THRESHOLD children for each node on the path to the
# root (partially_load_children pages them, with no ORDER BY). When an ancestor
# on the path is not on its parent's first page, the tree must still expand
# that ancestor and every level below it down to the requested class.
#
# The fixture is Root -> Sibling NNN (SIBLINGS of them) -> Middle NNN -> Leaf NNN,
# so Root has more children than fit on one page. Page order is up to the
# store, so each test asks the store which siblings landed on Root's first page
# and picks one that did not.
class TestClassTreeThreshold < LinkedData::TestOntologyCommon
  THRESHOLD = 99 # Concept::Tree#tree
  SIBLINGS = 150

  OWL_ACRONYM = 'TREETHRESHOLD'
  OWL_NS = 'http://example.org/tree_threshold#'
  SKOS_ACRONYM = 'TREETHRESHSKOS'
  SKOS_NS = 'http://example.org/tree_threshold_skos#'
  SKOS_SCHEME = "#{SKOS_NS}scheme"

  # submission_parse picks the format by matching substrings of the whole path
  # ("skos", "ttl", ...), so write to a fixed directory rather than a random
  # tmpdir. test/data/ontology_files/parse is git-ignored.
  FIXTURE_DIR = 'test/data/ontology_files/parse'

  def test_tree_expands_ancestor_beyond_first_page
    sub = owl_submission
    n = sibling_beyond_first_page(sub, OWL_NS)

    tree = class_in(sub, OWL_NS, "Leaf#{n}").tree

    assert_path_expanded(tree, OWL_NS, n)

    # Serialize the way /classes/:cls/tree does (its request_display sets
    # serialize_nested so children nest) and follow the path in the JSON.
    sub.bring(:ontology) if sub.bring?(:ontology)
    sub.ontology.bring(:acronym) if sub.ontology.bring?(:acronym)
    json = JSON.parse(LinkedData::Serializers::JSON.serialize(
      [tree], only: [:prefLabel, :hasChildren, :children, :obsolete, :subClassOf],
              params: { 'serialize_nested' => true }
    ))
    node = json.first
    %W[Sibling#{n} Middle#{n} Leaf#{n}].each do |name|
      node = node['children'].find { |c| c['@id'] == "#{OWL_NS}#{name}" }
      refute_nil node, "#{name} missing from the serialized tree"
    end
    assert_equal [], node['children']
    assert_equal false, node['hasChildren']
  end

  def test_tree_sorted_places_ancestor_beyond_first_page
    sub = owl_submission
    n = sibling_beyond_first_page(sub, OWL_NS)

    tree = class_in(sub, OWL_NS, "Leaf#{n}").tree_sorted

    assert_path_expanded(tree, OWL_NS, n)
    labels = tree.children.map(&:prefLabel)
    assert_equal labels.sort_by(&:downcase), labels
  end

  # The requested class itself beyond the first page was already handled
  # (appended as a leaf); keep it that way.
  def test_tree_appends_requested_class_beyond_first_page
    sub = owl_submission
    n = sibling_beyond_first_page(sub, OWL_NS)

    tree = class_in(sub, OWL_NS, "Sibling#{n}").tree

    assert_equal "#{OWL_NS}Root", tree.id.to_s
    assert_equal THRESHOLD + 1, tree.children.length
    target = tree.children.select { |c| c.id.to_s == "#{OWL_NS}Sibling#{n}" }
    assert_equal 1, target.length
    assert_equal [], target.first.children
    assert target.first.hasChildren
  end

  # Expanding the out-of-page ancestor reuses what the path load already
  # fetched: it must cost no more queries than a path whose ancestors are all
  # on the first page.
  def test_tree_beyond_first_page_issues_no_extra_queries
    sub = owl_submission
    out_n = sibling_beyond_first_page(sub, OWL_NS)
    in_n = first_page_siblings(sub, OWL_NS).min
    out_cls = class_in(sub, OWL_NS, "Leaf#{out_n}")
    in_cls = class_in(sub, OWL_NS, "Leaf#{in_n}")
    roots = sub.roots([:hasChildren, :isInActiveScheme, :isInActiveCollection])

    out_tree = nil
    in_queries = count_sparql_queries { in_cls.tree(roots: roots) }
    out_queries = count_sparql_queries { out_tree = out_cls.tree(roots: roots) }

    assert_path_expanded(out_tree, OWL_NS, out_n)
    assert_operator out_queries, :<=, in_queries,
      "tree through an ancestor beyond the first page issued #{out_queries} queries, " \
      "vs #{in_queries} through one on the first page"
  end

  def test_skos_tree_expands_ancestor_beyond_first_page
    sub = skos_submission
    n = sibling_beyond_first_page(sub, SKOS_NS)

    tree = class_in(sub, SKOS_NS, "Leaf#{n}").tree(concept_schemes: [SKOS_SCHEME])

    assert_path_expanded(tree, SKOS_NS, n)
    path_nodes(tree, SKOS_NS, n).each do |node|
      assert_equal [SKOS_SCHEME], node.isInActiveScheme.map(&:to_s), "isInActiveScheme of #{node.id}"
    end
  end

  private

  # Root's children are its first page plus the out-of-page Sibling n; the
  # path below Sibling n is fully expanded and everything else is collapsed.
  def assert_path_expanded(tree, ns, n)
    assert_equal "#{ns}Root", tree.id.to_s
    assert_equal THRESHOLD + 1, tree.children.length,
      "Root should list its first page plus the out-of-page Sibling#{n}"

    sibling, middle, leaf = path_nodes(tree, ns, n)
    refute_nil sibling, "Sibling#{n} missing under Root"
    assert_equal ["#{ns}Middle#{n}"], sibling.children.map { |c| c.id.to_s }, "Sibling#{n} not expanded"
    assert_equal ["#{ns}Leaf#{n}"], middle.children.map { |c| c.id.to_s }, "Middle#{n} not expanded"
    # The walk must reach the requested class itself, not a stand-in loaded as
    # someone's child: tree() empties the requested class's children.
    assert leaf.loaded_attributes.include?(:children), "the walk stopped before Leaf#{n}"
    assert_equal [], leaf.children

    tree.children.each do |c|
      next if c.equal?(sibling)

      assert_equal [], c.children, "off-path #{c.id} should be collapsed"
      assert c.hasChildren, "off-path #{c.id} should report hasChildren"
    end
    [tree, sibling, middle].each { |node| assert node.hasChildren, "#{node.id} hasChildren" }
    refute leaf.hasChildren
  end

  def path_nodes(tree, ns, n)
    sibling = tree.children.find { |c| c.id.to_s == "#{ns}Sibling#{n}" }
    middle = sibling&.children&.first
    leaf = middle&.children&.first
    [sibling, middle, leaf]
  end

  # The numbers of the siblings on Root's first page, from the same query
  # partially_load_children runs.
  def first_page_siblings(sub, ns)
    root = class_in(sub, ns, 'Root')
    ld = [:prefLabel, :definition, :synonym]
    ld += LinkedData::Models::Class.concept_is_in_attributes if sub.skos?
    page = LinkedData::Models::Class.where(parents: root).include(ld).in(sub).page(1, THRESHOLD).all
    assert_equal SIBLINGS, page.aggregate, 'Root should have every sibling as a child'
    page.map { |c| c.id.to_s.delete_prefix("#{ns}Sibling") }
  end

  def sibling_beyond_first_page(sub, ns)
    on_page = first_page_siblings(sub, ns)
    assert_equal THRESHOLD, on_page.length
    (all_siblings - on_page).min
  end

  def all_siblings
    (1..SIBLINGS).map { |i| format('%03d', i) }
  end

  def class_in(sub, ns, name)
    LinkedData::Models::Class.find(RDF::URI.new("#{ns}#{name}")).in(sub).first
  end

  def owl_submission
    parse_fixture(OWL_ACRONYM, 'tree_threshold.owl', owl_fixture, reasoning: true)
  end

  def skos_submission
    parse_fixture(SKOS_ACRONYM, 'tree_threshold.skos.rdf', skos_fixture,
                  reasoning: false, generate_missing_labels: false)
  end

  def parse_fixture(acronym, file_name, content, **options)
    unless LinkedData::Models::Ontology.find(acronym).first
      FileUtils.mkdir_p(FIXTURE_DIR)
      path = File.join(FIXTURE_DIR, file_name)
      begin
        File.write(path, content)
        submission_parse(acronym, "Tree threshold #{acronym}", path, 1,
                         process_rdf: true, index_search: false, run_metrics: false, **options)
      ensure
        FileUtils.rm_f(path)
      end
    end
    LinkedData::Models::Ontology.find(acronym).first.latest_submission(status: [:rdf])
  end

  def owl_fixture
    classes = owl_class('Root', 'Root', nil)
    all_siblings.each do |n|
      classes << owl_class("Sibling#{n}", "Sibling #{n}", 'Root')
      classes << owl_class("Middle#{n}", "Middle #{n}", "Sibling#{n}")
      classes << owl_class("Leaf#{n}", "Leaf #{n}", "Middle#{n}")
    end
    <<~XML
      <?xml version="1.0"?>
      <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
               xmlns:rdfs="http://www.w3.org/2000/01/rdf-schema#"
               xmlns:owl="http://www.w3.org/2002/07/owl#">
        <owl:Ontology rdf:about="http://example.org/tree_threshold"/>
      #{classes}</rdf:RDF>
    XML
  end

  def owl_class(name, label, parent)
    sub_class_of = parent ? %(<rdfs:subClassOf rdf:resource="#{OWL_NS}#{parent}"/>) : ''
    %(  <owl:Class rdf:about="#{OWL_NS}#{name}"><rdfs:label>#{label}</rdfs:label>#{sub_class_of}</owl:Class>\n)
  end

  def skos_fixture
    concepts = skos_concept('Root', 'Root', nil)
    all_siblings.each do |n|
      concepts << skos_concept("Sibling#{n}", "Sibling #{n}", 'Root')
      concepts << skos_concept("Middle#{n}", "Middle #{n}", "Sibling#{n}")
      concepts << skos_concept("Leaf#{n}", "Leaf #{n}", "Middle#{n}")
    end
    <<~XML
      <?xml version="1.0"?>
      <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
               xmlns:skos="http://www.w3.org/2004/02/skos/core#">
        <skos:ConceptScheme rdf:about="#{SKOS_SCHEME}">
          <skos:prefLabel>Tree threshold scheme</skos:prefLabel>
          <skos:hasTopConcept rdf:resource="#{SKOS_NS}Root"/>
        </skos:ConceptScheme>
      #{concepts}</rdf:RDF>
    XML
  end

  def skos_concept(name, label, broader)
    relation = if broader
                 %(<skos:broader rdf:resource="#{SKOS_NS}#{broader}"/>)
               else
                 %(<skos:topConceptOf rdf:resource="#{SKOS_SCHEME}"/>)
               end
    %(  <skos:Concept rdf:about="#{SKOS_NS}#{name}"><skos:prefLabel>#{label}</skos:prefLabel>) +
      %(<skos:inScheme rdf:resource="#{SKOS_SCHEME}"/>#{relation}</skos:Concept>\n)
  end
end
