# frozen_string_literal: true

# Loaded with RUBYOPT=-r, before RubyGems' CLI, Bundler or project code runs.
# A stand-in for the `gem` and `bundle` executables doing this themselves.
require_relative "application"
PocEntry::Application.start
