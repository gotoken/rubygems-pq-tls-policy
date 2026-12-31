# frozen_string_literal: true

module Gem
  module PqTlsPolicy
    # The Bundler versions this policy is tested with. The one place to
    # change when the tested range changes; see docs/launcher.md.
    module BundlerSupport
      # Oldest version whose metadata requests stay on Gem::Net::HTTP, where
      # the policy is checked, with the RubyGems versions tested. Bundler
      # 2.5.0 to 2.5.6 use ::Net::HTTP unless RubyGems has rubygems/net/http
      # (3.5.0 to 3.5.6), a pairing that is not tested; older ones always do.
      MIN_VERSION = Gem::Version.new("2.5.7")
      # Newest version the test suites ran with.
      MAX_TESTED_VERSION = Gem::Version.new("4.1.4")
      # Lets one exact newer version run under a required policy. Unsupported.
      OVERRIDE_ENV = "RUBYGEMS_GEM_SERVER_TLS_ALLOW_UNTESTED_BUNDLER"

      module_function

      # :too_old, :supported or :untested
      def status(version)
        version = Gem::Version.new(version.to_s)
        return :too_old if version < MIN_VERSION

        version > MAX_TESTED_VERSION ? :untested : :supported
      end

      def range
        "#{MIN_VERSION} to #{MAX_TESTED_VERSION}"
      end

      def override?(version, env = ENV)
        env[OVERRIDE_ENV].to_s == version.to_s
      end

      # Applies the rule for a Bundler newer than tested. Returns a warning to
      # print, or nil; raises where a required policy must not run.
      def untested_warning!(version, enforced, env = ENV)
        return unless status(version) == :untested

        message = "Bundler #{version} is newer than the versions tested with this policy (#{range})"
        return "#{message}; its connections are reported as far as this policy sees them." unless enforced

        if override?(version, env)
          return "#{message}; running it under a required policy because #{OVERRIDE_ENV}=#{version} is set. " \
            "This is unsupported: requests of this Bundler may not be checked."
        end

        raise UnsupportedRuntime,
          "#{message}; refusing to run it under a required policy. " \
          "To try it anyway, unsupported, set #{OVERRIDE_ENV}=#{version}"
      end
    end
  end
end
