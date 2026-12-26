require 'json'
require 'time'
require 'fileutils'
require_relative 'text'
require_relative 'status'
require_relative 'alerts'
require_relative 'logs'

module Dream
  module Signals
    module_function

    def status(c, report, hash, states, facts, failure)
      Status.build(c, report, hash, states, facts, failure)
    end

    def alerts(c, status)
      Alerts.deliver(c, status)
    end

    def record(c, run, level, block, text)
      Logs.record(c, run, level, block, text)
    end

    def log(c, last, run, follow, json)
      Logs.log(c, last, run, follow, json)
    end
  end
end
