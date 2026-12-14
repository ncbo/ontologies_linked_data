require 'bcrypt'

module LinkedData
  module Models
    module Users
      module Authentication

        def authenticate(pass)
          valid_password?(pass, self.passwordHash)
        end

        def valid_password?(pass, hash)
          return false if pass.nil? || hash.nil?
          begin
            BCrypt::Password.new(hash) == pass
          rescue BCrypt::Errors::InvalidHash
            return false
          end
        end

      end
    end
  end
end
