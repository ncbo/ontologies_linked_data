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
    assert_equal (Goo.backend_vo? ? 50_000 : 500_000), Goo.load_chunk_lines
  end
end
