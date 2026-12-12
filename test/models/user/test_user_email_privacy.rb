require_relative "../../test_case"

# Regression coverage for ncbo/bioportal-project#337: `email` must not be
# serialized for callers who are neither an administrator nor the owner of the
# record. Self-registration is open, so a valid API Key is not a privilege
# signal; only the identity in `Thread.current[:remote_user]` gates the field.
class TestUserEmailPrivacy < LinkedData::TestCase

  USERNAMES = %w[email_privacy_owner email_privacy_other email_privacy_admin].freeze

  def self.before_suite
    _delete_users

    USERNAMES.each do |username|
      user = LinkedData::Models::User.new(
        username: username,
        email: "#{username}@example.org",
        password: "email_privacy_pass"
      )
      user.save
      user.bring_remaining
      class_variable_set(:"@@#{username}", user)
    end

    @@email_privacy_admin.role = [
      LinkedData::Models::Users::Role.find(LinkedData::Models::Users::Role::ADMIN).first
    ]
    @@email_privacy_admin.save
  end

  def self.after_suite
    _delete_users
  end

  def self._delete_users
    USERNAMES.each do |username|
      user = LinkedData::Models::User.where(username: username).first
      user.delete unless user.nil?
    end
  end

  def teardown
    Thread.current[:remote_user] = nil
  end

  def owner
    @@email_privacy_owner
  end

  ##
  # Serialize the owner record the three ways a client can ask for attributes:
  # the default list, an explicit `include=email`, and `display=all`.
  def serializations_of_owner
    {
      "default" => owner.to_flex_hash,
      "include=email" => owner.to_flex_hash(only: [:email]),
      "display=all" => owner.to_flex_hash(all: true)
    }
  end

  def assert_email_hidden(message_suffix)
    serializations_of_owner.each do |path, hash|
      refute hash.key?(:email),
             "#{path}: email must not be serialized #{message_suffix}"
    end
  end

  def assert_email_visible(message_suffix)
    serializations_of_owner.each do |path, hash|
      assert_equal owner.email, hash[:email],
                   "#{path}: email must be serialized #{message_suffix}"
    end
  end

  def test_email_hidden_from_anonymous_caller
    Thread.current[:remote_user] = nil
    assert_email_hidden("for an unauthenticated caller")
  end

  def test_email_hidden_from_other_user
    Thread.current[:remote_user] = @@email_privacy_other
    assert_email_hidden("for a non-admin, non-owner caller")
  end

  def test_email_visible_to_owner
    Thread.current[:remote_user] = owner
    assert_email_visible("for the owner of the record")
  end

  # The owner check has to hold across instances, not just for the identical
  # object: the auth middleware loads its own copy of the user, so the
  # comparison is on `id` (an RDF::URI), not object identity.
  def test_email_visible_to_owner_loaded_as_a_separate_instance
    reloaded = LinkedData::Models::User.where(username: owner.username)
                                       .include(LinkedData::Models::User.attributes)
                                       .first
    refute_equal owner.object_id, reloaded.object_id
    Thread.current[:remote_user] = reloaded
    assert_email_visible("for the owner loaded as a separate instance")
  end

  def test_email_visible_to_admin
    Thread.current[:remote_user] = @@email_privacy_admin
    assert_email_visible("for an administrator")
  end

  # `email` stays in `serialize_default` so that authorized callers still get it
  # on a plain request; the filter, not the default list, is what hides it.
  def test_email_remains_in_serialize_default
    assert_includes LinkedData::Models::User.hypermedia_settings[:serialize_default], :email
  end

  def test_other_default_attributes_are_unaffected
    Thread.current[:remote_user] = @@email_privacy_other
    hash = owner.to_flex_hash
    assert_equal owner.username, hash[:username]
    assert hash.key?(:role)
  end
end
