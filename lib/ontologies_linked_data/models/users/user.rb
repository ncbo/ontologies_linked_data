require 'bcrypt'
require 'securerandom'
require 'ontologies_linked_data/models/users/authentication'
require 'ontologies_linked_data/models/users/role'
require 'ontologies_linked_data/models/users/subscription'
require 'ontologies_linked_data/models/users/oauth_authentication'

module LinkedData
  module Models
    class User < LinkedData::Models::Base
      include BCrypt
      include LinkedData::Models::Users::Authentication
      include LinkedData::Models::Users::OAuthAuthentication
      include LinkedData::Concerns::Analytics

      ANALYTICS_REDIS_FIELD = "user_analytics"
      PAGES_ANALYTICS_REDIS_FIELD = "pages_analytics"

      attr_accessor :show_apikey

      model :user, name_with: :username
      attribute :username, enforce: [:unique, :existence, :safe_text_56]
      attribute :email, enforce: [:existence, :email]
      attribute :role, enforce: [:role, :list], :default => lambda {|x| [LinkedData::Models::Users::Role.default]}
      attribute :firstName, enforce: [:safe_text_128]
      attribute :lastName, enforce: [:safe_text_128]
      attribute :subscribed, default: false
      attribute :githubId, enforce: [:unique]
      attribute :orcidId, enforce: [:unique]
      attribute :created, enforce: [:date_time], :default => lambda { |record| DateTime.now }
      attribute :lastLoginAt, enforce: [:date_time], :default => lambda { |record| DateTime.now }
      attribute :passwordHash, enforce: [:existence]
      attribute :apikey, enforce: [:unique], :default => lambda {|x| SecureRandom.uuid}
      attribute :subscription, enforce: [:list, :subscription]
      attribute :customOntology, enforce: [:list, :ontology]
      attribute :resetToken
      attribute :resetTokenExpireTime
      attribute :provisionalClasses, inverse: { on: :provisional_class, attribute: :creator }
      attribute :createdOntologies, enforce: [:list], handler: :load_created_ontologies

      # Hypermedia settings
      embed :subscription
      embed_values :role => [:role]
      serialize_default :username, :email, :role, :apikey
      serialize_never :passwordHash, :show_apikey, :resetToken, :resetTokenExpireTime
      serialize_filter lambda {|inst| filter_attributes(inst)}

      system_controlled :created, :resetToken, :resetTokenExpireTime, :lastLoginAt

      link_to LinkedData::Hypermedia::Link.new("createdOntologies", lambda {|s| "users/#{s.id.split('/').last}/ontologies"}, nil)

      # Cache
      cache_timeout 3600

      # Access control
      write_access :dup

      def self.show_apikey?(inst)
        # This could get called when we have an instance (serialization)
        # or when we are asking which attributes to load (controller)
        if inst.show_apikey
          return attributes
        else
          return attributes - [:apikey]
        end
      end

      def self.show_lastLoginAt?(attrs)
        unless Thread.current[:remote_user]&.admin?
          return attrs - [:lastLoginAt]
        end
        return attrs
      end

      ##
      # `email` is personal data, so it is only serialized for an administrator
      # or for the owner of the record being serialized. Self-registration is
      # open, so holding a valid API Key says nothing about privilege - the
      # caller's identity, never the key, is what gates this attribute.
      # See ncbo/bioportal-project#337.
      def self.show_email?(inst, attrs)
        return attrs if admin_or_owner?(inst)

        attrs - [:email]
      end

      ##
      # True when the request's authenticated user is an administrator, or is
      # the very user being serialized. `Thread.current[:remote_user]` is set by
      # Security::Authorization for every request carrying a resolvable API Key
      # (and re-pointed at the authenticated user by the API's
      # `update_current_user`); it is nil for unauthenticated requests, so this
      # fails closed.
      def self.admin_or_owner?(inst)
        remote_user = Thread.current[:remote_user]
        return false if remote_user.nil?
        return true if remote_user.admin?

        # `id` is an RDF::URI on persisted instances, and nil on unsaved ones.
        inst_id = inst.id if inst.respond_to?(:id)
        return false if inst_id.nil? || remote_user.id.nil?

        inst_id.to_s.eql?(remote_user.id.to_s)
      end

      def self.filter_attributes(inst)
        attrs = show_apikey?(inst)
        attrs = show_lastLoginAt?(attrs)
        attrs = show_email?(inst, attrs)
        attrs
      end

      def embedded_doc
        self.to_s
      end

      def initialize(attributes = {})
        # Don't allow passwordHash to be set here
        attributes.delete(:passwordHash)

        # If we found a password, create a hash
        if attributes.key?(:password)
          new_password = attributes.delete(:password)
          super(attributes)
          self.password = new_password
        else
          super(attributes)
        end
        self
      end

      def update_last_login
        self.lastLoginAt = DateTime.now
        self.save(override_security: true)
      end

      def save(*args)
        # Reset ontology cache if user changes their custom set
        if LinkedData.settings.enable_http_cache && self.modified_attributes.include?(:customOntology)
          Ontology.cache_collection_invalidate
          OntologySubmission.cache_collection_invalidate
        end

        super

        if args.first&.dig(:send_notifications)
          begin
            LinkedData::Utils::Notifications.new_user(self)
          rescue StandardError => e
            puts "Error on user creation notification: #{e.message}"
          end
        end
        self
      end

      def load_created_ontologies
        ontologies = []
        q = Goo.sparql_query_client.select(:id, :acronym, :administeredBy).distinct
               .from(Ontology.uri_type)
               .where(
                 [:id, LinkedData::Models::Ontology.attribute_uri(:administeredBy), :administeredBy],
                 [:id, LinkedData::Models::Ontology.attribute_uri(:acronym), :acronym],
                 )
               .filter("?administeredBy = <#{self.id}>")
        acronyms = q.execute.map { |o| o.acronym.to_s }
        return ontologies if acronyms.empty?
        filter_by_acronym = Goo::Filter.new(:acronym).regex("^(#{acronyms.join('|')})$")
        ontologies = Ontology.where.include(Ontology.goo_attrs_to_load([:all])).filter(filter_by_acronym).all
        return ontologies
      end

      def admin?
        return false unless persistent?
        # bring nested role.role only when needed; bring? is checked at both levels
        # so this is a no-op once cached for the request's remote_user
        if bring?(:role) || (instance_variable_defined?(:@role) && Array(@role).any? { |r| r.bring?(:role) })
          bring(role: [:role])
        end
        return false if role.empty?
        role.map {|r| r.role}.include?(LinkedData::Models::Users::Role::ADMIN)
      end

      def password=(new_password)
        @password = Password.create(new_password)
        set_passwordHash(@password)
      end

      def custom_ontology_id_set
        Set.new(self.customOntology.map {|o| o.id.to_s})
      end

      def to_s
        if self.bring?(:username)
          LinkedData::Utils::Triples.last_iri_fragment(self.id.to_s)
        else
          self.username.to_s
        end
      end

      def self.analytics_redis_key
        ANALYTICS_REDIS_FIELD
      end

      def self.page_visits_analytics
        load_data(PAGES_ANALYTICS_REDIS_FIELD)
      end

      private

      def set_passwordHash(password)
        self.passwordHash = password
      end

    end
  end
end
