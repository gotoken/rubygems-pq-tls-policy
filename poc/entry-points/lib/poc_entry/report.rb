# frozen_string_literal: true

module PocEntry
  # The application's formatting of structured results. It prints only fields
  # of the result, which holds no credentials, headers, paths or queries.
  module Report
    module_function

    def line(origin, result)
      connection = result["connection"]
      checks = result["checks"].map do |c|
        "#{c['rule']}=#{c['status']}(#{Array(c['observed']).first || '-'}) #{c['action']}: #{c['reason']}"
      end
      "[tls-policy] #{result['decision']} #{connection['host']}:#{connection['port']} " \
        "(#{origin}) #{checks.empty? ? 'no rules' : checks.join('; ')}"
    end
  end
end
