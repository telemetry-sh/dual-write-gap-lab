require "http/client"
require "http/server"
require "json"
require "option_parser"
require "uri"
require "./model"

module DualWriteGap
  module App
    extend self

    SECURITY_HEADERS = {
      "Cache-Control"           => "no-store",
      "Content-Security-Policy" => "default-src 'self'; connect-src 'self'; img-src 'self' data:; " \
                                   "style-src 'self'; script-src 'self'; base-uri 'none'; frame-ancestors 'none'",
      "Referrer-Policy"        => "no-referrer",
      "X-Content-Type-Options" => "nosniff",
      "X-Frame-Options"        => "DENY",
    }

    def run(arguments : Array(String))
      if arguments.includes?("--json")
        puts Simulation.run.to_pretty_json
        return
      end

      if arguments.includes?("--healthcheck")
        begin
          response = HTTP::Client.get("http://127.0.0.1:8080/healthz")
          exit(response.success? ? 0 : 1)
        rescue
          exit(1)
        end
      end

      host = ENV.fetch("HOST", "127.0.0.1")
      port = ENV.fetch("PORT", "8080").to_i?
      public_directory = File.expand_path(ENV.fetch("PUBLIC_DIR", default_public_directory))
      allowed_hosts = {"127.0.0.1", "localhost", "0.0.0.0"}

      unless allowed_hosts.includes?(host)
        STDERR.puts "HOST must be 127.0.0.1, localhost, or 0.0.0.0"
        exit 2
      end
      unless port && port.in?(1..65_535)
        STDERR.puts "PORT must be an integer from 1 to 65535"
        exit 2
      end
      unless Dir.exists?(public_directory)
        STDERR.puts "PUBLIC_DIR does not exist: #{public_directory}"
        exit 2
      end

      server = HTTP::Server.new do |context|
        SECURITY_HEADERS.each do |name, value|
          context.response.headers[name] = value
        end
        route(context, public_directory)
      rescue error
        context.response.status_code = 500
        context.response.content_type = "application/json; charset=utf-8"
        {error: "internal server error"}.to_json(context.response)
      end

      address = server.bind_tcp(host, port)
      display_host = host == "0.0.0.0" ? "127.0.0.1" : host
      puts({event: "server.started", url: "http://#{display_host}:#{address.port}"}.to_json)
      STDOUT.flush
      server.listen
    end

    private def default_public_directory : String
      candidates = [File.expand_path("public", Dir.current)]

      if executable_path = Process.executable_path
        executable_directory = File.dirname(executable_path)
        candidates << File.join(executable_directory, "public")
        candidates << File.expand_path("../public", executable_directory)
      end

      candidates.find { |path| Dir.exists?(path) } || candidates.first
    end

    private def route(context : HTTP::Server::Context, public_directory : String)
      request = context.request
      unless request.method == "GET"
        json_response(context, 405, {error: "method not allowed"})
        return
      end

      case request.path
      when "/healthz"
        context.response.content_type = "text/plain; charset=utf-8"
        context.response.print "ok"
      when "/api/simulate"
        config = Config.from_query(request.query_params)
        context.response.content_type = "application/json; charset=utf-8"
        Simulation.run(config).to_json(context.response)
      when "/", "/index.html"
        file_response(context, File.join(public_directory, "index.html"), "text/html; charset=utf-8")
      when "/styles.css"
        file_response(context, File.join(public_directory, "styles.css"), "text/css; charset=utf-8")
      when "/app.js"
        file_response(context, File.join(public_directory, "app.js"), "text/javascript; charset=utf-8")
      else
        json_response(context, 404, {error: "not found"})
      end
    end

    private def file_response(context : HTTP::Server::Context, path : String, content_type : String)
      context.response.content_type = content_type
      File.open(path) { |file| IO.copy(file, context.response) }
    end

    private def json_response(context : HTTP::Server::Context, status : Int32, value)
      context.response.status_code = status
      context.response.content_type = "application/json; charset=utf-8"
      value.to_json(context.response)
    end
  end
end

DualWriteGap::App.run(ARGV)
