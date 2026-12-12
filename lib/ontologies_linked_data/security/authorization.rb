require 'set'

module LinkedData
  module Security
    class Authorization
      APIKEYS_FOR_AUTHORIZATION = {}
      USER_APIKEY_PARAM = 'userapikey'.freeze
      API_KEY_PARAM = 'apikey'.freeze

      KEYLESS_METHODS = %w[GET HEAD].freeze

      # keyless_requests: requests that are served without an API key, each
      # given as a path with an optional query string ("/search?q=melanoma").
      # A request qualifies only if it is a GET or HEAD for exactly that path
      # with exactly those query parameters and no body parameters. It runs
      # with no user, like any other request that carries no API key.
      def initialize(app = nil, keyless_requests: [])
        @app = app
        @keyless_requests = Set.new(keyless_requests.map { |url| self.class.parse_keyless_request(url) })
      end

      def self.parse_keyless_request(url)
        path, query = url.split('?', 2)
        [path, Rack::Utils.parse_query(query.to_s)]
      end

      ROUTES_THAT_BYPASS_SECURITY = Set.new([
                                              "/",
                                              "/documentation",
                                              "/jsonview/jsonview.css",
                                              "/jsonview/jsonview.js"
                                            ])

      def call(env)
        # Thread.current outlives the request: app servers reuse threads, so
        # a user stored by an earlier request would otherwise still be seen by
        # Base#write_permission_check and the User serialization filters.
        # Start and end every request with no user.
        Thread.current[:remote_user] = nil

        req = Rack::Request.new(env)
        params = req.params

        apikey = find_apikey(env, params)
        status = 200
        error_message = ''

        if !apikey
          status = 401
          error_message = <<-MESSAGE
            You must provide an API Key either using the query-string parameter `apikey` or the `Authorization` header: `Authorization: apikey token=my_apikey`. 
            Your API Key can be obtained by logging in at #{LinkedData.settings.ui_host}/account"
          MESSAGE
        elsif !authorized?(apikey, env)
          status = 401
          error_message = "You must provide a valid API Key. Your API Key can be obtained by logging in at #{LinkedData.settings.ui_host}/account"
        end

        response = {
          status: status,
          error: error_message
        }

        if status.eql?(401) && !bypass?(env)
          LinkedData::Serializer.build_response(env, status: status, body: response)
        else
          # unfrozen params so that they can be encoded by Rack using occurring after updating the gem RDF to  v3.0
          env["rack.request.form_hash"]&.transform_values!(&:dup)
          env["rack.request.query_hash"]&.transform_values!(&:dup)
          # Routes that bypass security run even with a missing or invalid
          # key; only remember a key that was accepted, so a bad one doesn't
          # replace a good key the browser already holds.
          key_accepted = status.eql?(200)
          status, headers, response = @app.call(env)
          save_apikey_in_cookie(env, headers, apikey, params) if key_accepted
          [status, headers, response]
        end
      ensure
        Thread.current[:remote_user] = nil
      end

      # Skip auth unless security is enabled or for routes we know should be allowed
      def bypass?(env)
        !LinkedData.settings.enable_security \
          || ROUTES_THAT_BYPASS_SECURITY.include?(env["REQUEST_PATH"]) \
          || keyless_request?(env)
      end

      def keyless_request?(env)
        return false if @keyless_requests.empty?
        return false unless KEYLESS_METHODS.include?(env["REQUEST_METHOD"])

        req = Rack::Request.new(env)
        # Middleware that runs earlier may add to the parsed query parameters
        # or turn a request body into parameters, so compare the query string
        # as it was sent and refuse anything that carries body parameters.
        return false unless req.POST.empty?

        @keyless_requests.include?([req.path, Rack::Utils.parse_query(env["QUERY_STRING"].to_s)])
      end

      ##
      # Inject a cookie with the API Key if it is present and we're in HTML content type
      COOKIE_APIKEY_PARAM = "ncbo_apikey"
      # Each HTML response with an accepted key renews the cookie, so this is
      # how long a browser keeps the key after its last visit.
      COOKIE_APIKEY_LIFETIME = 30 * 24 * 60 * 60

      def save_apikey_in_cookie(env, headers, apikey, params)
        # If we're using HTML, inject the apikey in a cookie (ignores bad accept headers)
        best = nil
        begin
          best = LinkedData::Serializer.best_response_type(env, params)
        rescue LinkedData::Serializer::AcceptHeaderError
          # Ignored
        end

        return unless best == LinkedData::MediaTypes::HTML

        Rack::Utils.set_cookie_header!(headers, COOKIE_APIKEY_PARAM, {
          value: apikey,
          path: '/',
          expires: Time.now + COOKIE_APIKEY_LIFETIME,
          # Keep the browser from attaching the key to requests that other
          # sites start (CSRF), from exposing it to page scripts, and from
          # sending it over plain HTTP once it was set over HTTPS.
          same_site: :lax,
          http_only: true,
          secure: Rack::Request.new(env).ssl?
        })
      end

      def find_apikey(env, params)
        apikey = user_apikey(env, params)
        return apikey if apikey

        apikey = params[API_KEY_PARAM]
        return apikey if apikey

        apikey = request_header_apikey(env)
        return apikey if apikey

        cookie_apikey(env)
      end

      def authorized?(apikey, env)
        return false if apikey.nil?

        if APIKEYS_FOR_AUTHORIZATION.key?(apikey)
          store_user(APIKEYS_FOR_AUTHORIZATION[apikey], env)
        else
          # Exclude inverse attributes (e.g. :provisionalClasses) from the auth load —
          # they fan out across all referencing instances and aren't needed to
          # establish identity.
          # TODO: this could be tightened further to an explicit allowlist
          # (:username, :customOntology, role: [:role] are the only attrs the
          # middleware and access-control checks actually read on every request);
          # leaving forward scalars in for now to avoid surprising any callers
          # that quietly depend on profile fields being preloaded.
          attrs_to_load = LinkedData::Models::User.attributes(:all) - LinkedData::Models::User.attributes(:inverse)
          user = LinkedData::Models::User.where(apikey: apikey)
                                         .include(attrs_to_load)
                                         .first
          return false if user.nil?

          # This will kind-of break if multiple apikeys exist
          # Though it is also kind-of ok since we just want to know if a user with corresponding key exists

          store_user(user, env)
        end
        true
      end

      def store_user(user, env)
        Thread.current[:remote_user] = user
        env.update("REMOTE_USER" => user)
      end

      private

      def request_header_apikey(env)
        header_auth = get_header_auth(env)
        return if header_auth.empty?

        auth_type, token_string = header_auth.split(/\s+/, 2)
        return unless auth_type&.downcase == API_KEY_PARAM
        return if token_string.nil? || token_string.empty?

        token = Rack::Utils.parse_query(token_string)
        return if token['token'].nil? || token['token'].empty?
        # Strip spaces from start and end of string
        apikey = token['token'].gsub(/\"/, "")
        # If the user apikey is passed, use that instead
        if token[USER_APIKEY_PARAM] && !token[USER_APIKEY_PARAM].empty?
          apikey_authed = authorized?(apikey, env)
          return unless apikey_authed

          apikey = token[USER_APIKEY_PARAM].gsub(/\"/, "")
        end
        apikey
      end

      def cookie_apikey(env)
        return unless env["HTTP_COOKIE"]

        cookie = Rack::Utils.parse_cookies(env)
        cookie[COOKIE_APIKEY_PARAM]
      end

      def get_header_auth(env)
        env["HTTP_AUTHORIZATION"] || env["Authorization"] || ''
      end

      def user_apikey(env, params)
        return unless (params["apikey"] && params["userapikey"])

        apikey_authed = authorized?(params[API_KEY_PARAM], env)

        return unless apikey_authed

        params[USER_APIKEY_PARAM]
      end

    end
  end
end
