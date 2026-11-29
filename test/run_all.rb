# test/run_all.rb
# Entry point for Ruby unit tests. Each test file is independent and may also
# be run directly via `ruby test/test_<name>.rb`.

#
# test_hmi_job.rb defines its own simulated Sketchup module (HMI Export
# extension) that clashes with the plugin's test doubles, so it runs in a
# separate process: `ruby test/test_hmi_job.rb`.

require "minitest/autorun"

SEPARATE = %w[test_hmi_job.rb].freeze

Dir[File.join(__dir__, "test_*.rb")].sort.each do |f|
  next if SEPARATE.include?(File.basename(f))
  require_relative File.basename(f, ".rb")
end
