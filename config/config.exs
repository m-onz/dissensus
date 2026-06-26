import Config

# Where the corpus DETS file and findings JSON are written.
config :dissensus, data_dir: "data"

# Keep test artifacts out of the real data dir.
if config_env() == :test do
  config :dissensus, data_dir: "tmp/test_data"
end
