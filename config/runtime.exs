import Config

for {setting, variable} <- [
      process_boards: "PROCESS_BOARDS",
      board_actions: "BOARD_ACTIONS",
      board_drag: "BOARD_DRAG"
    ] do
  enabled =
    case System.get_env(variable, "true") do
      "true" -> true
      "false" -> false
      _ -> raise "#{variable} must be true or false"
    end

  config :instantflow, [{setting, enabled}]
end

broker_socket =
  case System.get_env("PYTHON_BROKER_SOCKET") do
    "" -> nil
    value -> value
  end

config :instantflow,
  calculation_execution: System.get_env("PYTHON_EXECUTION") == "true",
  calculation_worker: System.get_env("PYTHON_EXECUTION") == "true",
  calculation_broker_url: System.get_env("PYTHON_BROKER_URL", "http://127.0.0.1:4010"),
  calculation_broker_token: System.get_env("PYTHON_BROKER_TOKEN"),
  calculation_broker_socket: broker_socket

retention_interval = String.to_integer(System.get_env("RETENTION_INTERVAL_MS", "60000"))
retention_batch = String.to_integer(System.get_env("RETENTION_BATCH_SIZE", "100"))

unless retention_interval in 1_000..3_600_000,
  do: raise("RETENTION_INTERVAL_MS must be between 1000 and 3600000")

unless retention_batch in 1..1000, do: raise("RETENTION_BATCH_SIZE must be between 1 and 1000")

config :instantflow,
  maintenance_interval_ms: retention_interval,
  maintenance_batch_size: retention_batch

if operator_url = System.get_env("OPERATOR_DATABASE_URL") do
  config :instantflow, Instantflow.OperatorRepo,
    url: operator_url,
    priv: "priv/repo",
    log: false,
    pool_size: 2
end

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/instantflow start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :instantflow, InstantflowWeb.Endpoint, server: true
end

config :instantflow, InstantflowWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :instantflow, InstantflowWeb.Endpoint,
    live_reload: [
      web_console_logger: false,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/instantflow_web/router\.ex$"E,
        ~r"lib/instantflow_web/(controllers|live|components)/.*\.(ex|heex)$"E
      ]
    ]
end

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :instantflow, Instantflow.Repo,
    # ssl: true,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  config :instantflow, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :instantflow, InstantflowWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :instantflow, InstantflowWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :instantflow, InstantflowWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.
end
