# frozen_string_literal: true

module Gem
  module PqTlsPolicy
    # What the caller set when this was loaded: a Gemfile, which runs later,
    # grants nothing. A loaded Bundler keeps the environment from before it.
    START_ENV = (defined?(::Bundler) && ::Bundler.respond_to?(:original_env) ?
      ::Bundler.original_env : ENV.to_h).freeze

    # Which versions of RubyGems or Bundler a required policy runs with. The
    # one place to change when the tested versions change.
    class VersionSupport
      INCOMPATIBLE = %i[too_old known_bad].freeze
      private_constant :INCOMPATIBLE

      attr_reader :name, :min, :override_env

      # tested: minor => newest fully tested patch. known_bad: requirements for
      # versions with a confirmed incompatibility, besides those below min.
      def initialize(name:, tested:, override_env:, min: nil, known_bad: [], recovery: nil)
        @name = name
        @min = min && Gem::Version.new(min)
        @tested = tested.transform_values { |patch| Gem::Version.new(patch) }.freeze
        @known_bad = known_bad.map { |requirement| Gem::Requirement.new(requirement) }.freeze
        @override_env = override_env
        @recovery = recovery
      end

      # :too_old, :known_bad, :prerelease, :supported, :newer_patch or
      # :unlisted (a minor or major that is not listed), judged in this order.
      def status(version)
        version = Gem::Version.new(version.to_s)
        return :too_old if min && version < min
        return :known_bad if @known_bad.any? { |requirement| requirement.satisfied_by?(version) }
        return :prerelease if version.prerelease?

        newest = @tested[version.segments.first(2).join(".")]
        return :unlisted unless newest

        version > newest ? :newer_patch : :supported
      end

      def override?(version, env = START_ENV)
        env[override_env].to_s == version.to_s
      end

      # True where a required policy decides by probing the loaded version.
      def needs_probe?(version, env = START_ENV)
        case status(version)
        when :newer_patch then true
        when :prerelease, :unlisted then override?(version, env)
        else false
        end
      end

      # Returns a warning to print, or nil; raises where a required policy must
      # not run. The block is called only where needs_probe? and enforced, and
      # returns nil or why the version is not to be trusted. The override covers
      # a version that is not tested, never a failed probe or an incompatibility.
      def check!(version, enforced, env = START_ENV, note: nil)
        state = status(version)
        return if state == :supported

        subject = "#{name} #{version}"
        if INCOMPATIBLE.include?(state)
          message = "#{subject} is incompatible with this policy"
          refuse!("#{message}; refusing to run it under a required policy.") if enforced
          return warning("#{message}; some requests may not be checked.", note)
        end

        untested = "#{subject} is not tested with this policy#{', being a prerelease' if state == :prerelease}"
        tested = "Newest tested patches: #{@tested.values.join(', ')}."
        return warning("#{untested}; some requests may not be checked. #{tested}", note) unless enforced

        allowed = state != :newer_patch && override?(version, env)
        unless state == :newer_patch || allowed
          refuse!("#{untested}; refusing to run it under a required policy. #{tested} " \
            "To try it, unsupported, set #{override_env}=#{version}; it is still probed.")
        end

        problem = yield
        refuse!("#{subject} #{problem}; refusing to run it under a required policy.") if problem

        because = " because #{override_env}=#{version} is set" if allowed
        warning("#{untested}. It runs#{because}: a probe of its known request paths reached the policy, " \
          "but some requests may not be checked.", note)
      end

      private

      def warning(message, note)
        [message, note].compact.join(" ")
      end

      def refuse!(message)
        raise UnsupportedRuntime, [message, @recovery].compact.join(" ")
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

    # Only judged from RubyGems 3.5 on, which ships Gem::Net::HTTP.
    RubygemsSupport = VersionSupport.new(
      name: "RubyGems",
      tested: { "3.5" => "3.5.23", "3.6" => "3.6.9", "3.7" => "3.7.2", "4.0" => "4.0.26", "4.1" => "4.1.4" },
      override_env: "RUBYGEMS_GEM_SERVER_TLS_ALLOW_UNTESTED_RUBYGEMS",
      recovery: "To update this gem, get its newer .gem file by a trusted route and run " \
        "`gem install --local FILE` (its dependencies must already be installed). " \
        "Only if that is not possible, unset the policy variables for that one command."
    )
  end
end
