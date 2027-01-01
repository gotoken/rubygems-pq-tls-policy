# frozen_string_literal: true

module Gem
  module PqTlsPolicy
    # Which versions of RubyGems or Bundler a required policy runs with. The
    # one place to change when the tested versions change.
    class VersionSupport
      attr_reader :name, :min, :override_env

      # tested: minor => highest tested patch. known_bad: requirements for
      # versions with a confirmed incompatibility, besides those below min.
      def initialize(name:, min:, tested:, override_env:, known_bad: [])
        @name = name
        @min = Gem::Version.new(min)
        @tested = tested.transform_values { |patch| Gem::Version.new(patch) }.freeze
        @known_bad = known_bad.map { |requirement| Gem::Requirement.new(requirement) }.freeze
        @override_env = override_env
      end

      # :too_old, :known_bad, :tested, :newer_patch or :new_minor. A prerelease
      # was not tested itself, so it is never :tested.
      def status(version)
        version = Gem::Version.new(version.to_s)
        return :too_old if version < min
        return :known_bad if @known_bad.any? { |requirement| requirement.satisfied_by?(version) }

        highest = @tested[version.release.segments.first(2).join(".")]
        return :new_minor unless highest

        version.prerelease? || version > highest ? :newer_patch : :tested
      end

      def range
        "#{min} to #{@tested.values.max}"
      end

      def override?(version, env = ENV)
        env[override_env].to_s == version.to_s
      end

      # Returns a warning to print, or nil; raises where a required policy must
      # not run. The block is called only to decide on a newer patch release,
      # and returns nil or why its request paths are not known to be covered.
      # A version below min is the caller's business.
      def check!(version, enforced, env = ENV)
        state = status(version)
        return if state == :tested || state == :too_old

        message = "#{name} #{version} " +
          (state == :known_bad ? "is known not to work with this policy" : "is newer than the versions tested with this policy (#{range})")
        return "#{message}; its connections are reported as far as this policy sees them." unless enforced
        raise UnsupportedRuntime, "#{message}; refusing to run it under a required policy" if state == :known_bad

        if override?(version, env)
          return "#{message}; running it under a required policy because #{override_env}=#{version} is set. " \
            "This is unsupported: its requests may not be checked."
        end

        if state == :newer_patch
          problem = yield
          unless problem
            return "#{message}; running it under a required policy because its known request paths " \
              "reach the policy. This is a probe, not a test of this version."
          end
          message = "#{message} and #{problem}"
        end

        raise UnsupportedRuntime,
          "#{message}; refusing to run it under a required policy. " \
          "To try it anyway, unsupported, set #{override_env}=#{version}"
      end
    end

    # Bundler 2.5.0 to 2.5.6 use ::Net::HTTP unless RubyGems has
    # rubygems/net/http (3.5.0 to 3.5.6), a pairing that is not tested; older
    # ones always do.
    BundlerSupport = VersionSupport.new(
      name: "Bundler", min: "2.5.7",
      tested: { "2.5" => "2.5.23", "2.6" => "2.6.9", "2.7" => "2.7.2", "4.0" => "4.0.26", "4.1" => "4.1.4" },
      override_env: "RUBYGEMS_GEM_SERVER_TLS_ALLOW_UNTESTED_BUNDLER"
    )

    # Older RubyGems has no Gem::Net::HTTP and is handled apart from this.
    RubygemsSupport = VersionSupport.new(
      name: "RubyGems", min: "3.5.0",
      tested: { "3.5" => "3.5.23", "3.6" => "3.6.9", "3.7" => "3.7.2", "4.0" => "4.0.26", "4.1" => "4.1.4" },
      override_env: "RUBYGEMS_GEM_SERVER_TLS_ALLOW_UNTESTED_RUBYGEMS"
    )
  end
end
