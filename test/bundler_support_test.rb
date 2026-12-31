# frozen_string_literal: true

require_relative "test_helper"

class BundlerSupportTest < Minitest::Test
  Support = Gem::PqTlsPolicy::BundlerSupport

  def test_range
    assert_equal :too_old, Support.status("2.4.22")
    assert_equal :too_old, Support.status("2.5.6")
    assert_equal :supported, Support.status("2.5.7")
    assert_equal :supported, Support.status(Support::MAX_TESTED_VERSION)
    assert_equal :untested, Support.status(Support::MAX_TESTED_VERSION.bump)
    assert_equal :untested, Support.status("#{Support::MAX_TESTED_VERSION}.1")
    assert_equal :untested, Support.status("5.0.0.dev")
  end

  def test_tested_and_older_versions_need_nothing
    assert_nil Support.untested_warning!("4.1.4", true, {})
    assert_nil Support.untested_warning!("2.4.22", true, {})
  end

  def test_newer_version_is_refused_when_enforced
    error = assert_raises(Gem::PqTlsPolicy::UnsupportedRuntime) { Support.untested_warning!("99.0", true, {}) }
    assert_includes error.message, "refusing to run it under a required policy"
  end

  def test_override_must_name_the_exact_version
    env = { Support::OVERRIDE_ENV => "99.0" }

    assert_includes Support.untested_warning!("99.0", true, env), "This is unsupported"
    %w[99.0.0 99 99.1 1 true].each do |other|
      assert_raises(Gem::PqTlsPolicy::UnsupportedRuntime, other) do
        Support.untested_warning!("99.0", true, { Support::OVERRIDE_ENV => other })
      end
    end
  end

  def test_override_does_not_admit_an_older_bundler
    assert_equal :too_old, Support.status("2.4.22")
    assert_nil Support.untested_warning!("2.4.22", true, { Support::OVERRIDE_ENV => "2.4.22" })
  end

  def test_newer_version_only_warns_when_observing
    assert_includes Support.untested_warning!("99.0", false, {}), "newer than the versions tested"
  end
end
