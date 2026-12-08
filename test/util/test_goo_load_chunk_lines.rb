require_relative '../test_case'

# LinkedData.settings.goo_load_chunk_lines reaches goo's bulk-load chunk size.
class TestGooLoadChunkLines < LinkedData::TestCase
  def setup
    @original = LinkedData.settings.goo_load_chunk_lines
  end

  def teardown
    LinkedData.settings.goo_load_chunk_lines = @original
    LinkedData.connect_goo
  end

  def test_setting_overrides_goo_chunk_size
    LinkedData.settings.goo_load_chunk_lines = 12_345
    LinkedData.connect_goo
    assert_equal 12_345, Goo.load_chunk_lines
  end

  def test_unset_uses_goo_backend_default
    LinkedData.settings.goo_load_chunk_lines = 12_345
    LinkedData.connect_goo
    LinkedData.settings.goo_load_chunk_lines = nil
    LinkedData.connect_goo
    backend = Goo.sparql_backend_name.to_s.downcase
    expected = Goo::DEFAULT_LOAD_CHUNK_LINES.fetch(backend, Goo::FALLBACK_LOAD_CHUNK_LINES)
    assert_equal expected, Goo.load_chunk_lines
  end
end
