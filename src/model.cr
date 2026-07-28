require "json"
require "http/params"

module DualWriteGap
  struct Config
    include JSON::Serializable

    getter orders_per_second : Int32
    getter minutes : Int32
    getter database_failure_percent : Float64
    getter publish_failure_percent : Float64
    getter acknowledgement_loss_percent : Float64
    getter relay_batch_size : Int32
    getter relay_interval_seconds : Int32
    getter relay_pause_seconds : Int32
    getter consumer_dedupe_minutes : Int32
    getter publish_retries : Int32
    getter alert_age_seconds : Int32

    def initialize(
      @orders_per_second = 80,
      @minutes = 15,
      @database_failure_percent = 2.0,
      @publish_failure_percent = 5.0,
      @acknowledgement_loss_percent = 3.0,
      @relay_batch_size = 500,
      @relay_interval_seconds = 5,
      @relay_pause_seconds = 45,
      @consumer_dedupe_minutes = 60,
      @publish_retries = 3,
      @alert_age_seconds = 30,
    )
    end

    def self.from_query(query : HTTP::Params) : Config
      defaults = Config.new
      baseline = query["orders_per_second"]?.try(&.to_i?) || defaults.orders_per_second
      minutes = query["minutes"]?.try(&.to_i?) || defaults.minutes
      database_failures =
        finite_float(query["database_failure_percent"]?, defaults.database_failure_percent)
      publish_failures =
        finite_float(query["publish_failure_percent"]?, defaults.publish_failure_percent)
      acknowledgement_loss =
        finite_float(query["acknowledgement_loss_percent"]?, defaults.acknowledgement_loss_percent)
      batch_size = query["relay_batch_size"]?.try(&.to_i?) || defaults.relay_batch_size
      relay_interval = query["relay_interval_seconds"]?.try(&.to_i?) || defaults.relay_interval_seconds
      relay_pause = query["relay_pause_seconds"]?.try(&.to_i?) || defaults.relay_pause_seconds
      dedupe_minutes = query["consumer_dedupe_minutes"]?.try(&.to_i?) || defaults.consumer_dedupe_minutes
      retries = query["publish_retries"]?.try(&.to_i?) || defaults.publish_retries
      alert_age = query["alert_age_seconds"]?.try(&.to_i?) || defaults.alert_age_seconds

      Config.new(
        orders_per_second: baseline.clamp(1, 1_000),
        minutes: minutes.clamp(1, 60),
        database_failure_percent: database_failures.clamp(0.0, 30.0),
        publish_failure_percent: publish_failures.clamp(0.0, 50.0),
        acknowledgement_loss_percent: acknowledgement_loss.clamp(0.0, 30.0),
        relay_batch_size: batch_size.clamp(10, 5_000),
        relay_interval_seconds: relay_interval.clamp(1, 60),
        relay_pause_seconds: relay_pause.clamp(0, 600),
        consumer_dedupe_minutes: dedupe_minutes.clamp(0, 1_440),
        publish_retries: retries.clamp(0, 10),
        alert_age_seconds: alert_age.clamp(1, 600),
      )
    end

    private def self.finite_float(raw : String?, fallback : Float64) : Float64
      parsed = raw.try(&.to_f?)
      parsed && parsed.finite? ? parsed : fallback
    end
  end

  struct FlowPoint
    include JSON::Serializable

    getter second : Int32
    getter database_commits : Int64
    getter broker_deliveries : Int64
    getter consumer_effects : Int64
    getter inconsistency_events : Int64
    getter outbox_depth : Int64
    getter oldest_outbox_age_seconds : Int32
    getter relay_paused : Bool

    def initialize(
      @second,
      @database_commits,
      @broker_deliveries,
      @consumer_effects,
      @inconsistency_events,
      @outbox_depth,
      @oldest_outbox_age_seconds,
      @relay_paused,
    )
    end
  end

  struct LedgerEntry
    include JSON::Serializable

    getter order_id : String
    getter database : String
    getter outbox : String
    getter publish_attempts : Int32
    getter broker_deliveries : Int32
    getter consumer_effects : Int32
    getter state : String
    getter trace_id : String

    def initialize(
      @order_id,
      @database,
      @outbox,
      @publish_attempts,
      @broker_deliveries,
      @consumer_effects,
      @state,
      @trace_id,
    )
    end
  end

  struct StrategyMetrics
    include JSON::Serializable

    getter attempted_orders : Int64
    getter committed_orders : Int64
    getter published_events : Int64
    getter downstream_effects : Int64
    getter missing_events : Int64
    getter phantom_events : Int64
    getter duplicate_deliveries : Int64
    getter duplicate_effects : Int64
    getter pending_outbox_rows : Int64
    getter max_outbox_depth : Int64
    getter max_outbox_age_seconds : Int32
    getter event_fidelity_percent : Float64
    getter detection_delay_seconds : Int32
    getter diagnostic_coverage_percent : Float64
    getter recovery_seconds : Int32

    def initialize(
      @attempted_orders,
      @committed_orders,
      @published_events,
      @downstream_effects,
      @missing_events,
      @phantom_events,
      @duplicate_deliveries,
      @duplicate_effects,
      @pending_outbox_rows,
      @max_outbox_depth,
      @max_outbox_age_seconds,
      @event_fidelity_percent,
      @detection_delay_seconds,
      @diagnostic_coverage_percent,
      @recovery_seconds,
    )
    end
  end

  struct StrategyResult
    include JSON::Serializable

    getter key : String
    getter name : String
    getter kicker : String
    getter description : String
    getter tradeoff : String
    getter semantics : String
    getter color : String
    getter recommended : Bool
    getter metrics : StrategyMetrics
    getter series : Array(FlowPoint)
    getter ledger : Array(LedgerEntry)

    def initialize(
      @key,
      @name,
      @kicker,
      @description,
      @tradeoff,
      @semantics,
      @color,
      @recommended,
      @metrics,
      @series,
      @ledger,
    )
    end
  end

  struct SimulationResult
    include JSON::Serializable

    getter model : String
    getter config : Config
    getter relay_pause_start_second : Int32
    getter strategies : Array(StrategyResult)

    def initialize(@model, @config, @relay_pause_start_second, @strategies)
    end
  end

  private record StrategyState,
    attempted : Int64,
    committed : Int64,
    published : Int64,
    effects : Int64,
    missing : Int64,
    phantom : Int64,
    duplicate_deliveries : Int64,
    duplicate_effects : Int64,
    pending : Int64,
    max_depth : Int64,
    max_age : Int32,
    recovery : Int32,
    series : Array(FlowPoint)

  module Simulation
    extend self

    DEFAULT_CONFIG = Config.new

    def run(config : Config = DEFAULT_CONFIG) : SimulationResult
      duration = config.minutes * 60
      pause_start = duration // 2
      strategies = [
        direct_database_first(config, duration, pause_start),
        direct_broker_first(config, duration, pause_start),
        transactional_outbox(config, duration, pause_start, deduplicate: false),
        transactional_outbox(config, duration, pause_start, deduplicate: true),
      ]

      SimulationResult.new(
        model: "deterministic order, database, outbox, broker, and consumer state machine",
        config: config,
        relay_pause_start_second: pause_start,
        strategies: strategies,
      )
    end

    private def fraction_count(total : Int64, percent : Float64, tick : Int32, salt : Int32) : Int64
      return 0_i64 if total <= 0 || percent <= 0

      expected = total.to_f * percent / 100.0
      whole = expected.floor.to_i64
      fraction = expected - whole
      sample = ((tick.to_i64 * salt + salt * 17_i64) % 10_007).to_f / 10_007.0
      whole + (sample < fraction ? 1_i64 : 0_i64)
    end

    private def sample_point?(
      second : Int32,
      duration : Int32,
      pause_start : Int32,
      pause_end : Int32,
    ) : Bool
      interval = Math.max(1, duration // 60)
      second == 1 || second == duration || second % interval == 0 ||
        second == pause_start || second == pause_end
    end

    private def fidelity(committed : Int64, missing : Int64, phantom : Int64, duplicates : Int64) : Float64
      denominator = Math.max(1_i64, committed)
      errors = missing + phantom + duplicates
      Math.max(0.0, (1.0 - errors.to_f / denominator) * 100.0).round(2)
    end

    private def metrics(
      state : StrategyState,
      detection_delay : Int32,
      diagnostic_coverage : Float64,
    ) : StrategyMetrics
      StrategyMetrics.new(
        attempted_orders: state.attempted,
        committed_orders: state.committed,
        published_events: state.published,
        downstream_effects: state.effects,
        missing_events: state.missing,
        phantom_events: state.phantom,
        duplicate_deliveries: state.duplicate_deliveries,
        duplicate_effects: state.duplicate_effects,
        pending_outbox_rows: state.pending,
        max_outbox_depth: state.max_depth,
        max_outbox_age_seconds: state.max_age,
        event_fidelity_percent: fidelity(state.committed, state.missing, state.phantom, state.duplicate_effects),
        detection_delay_seconds: detection_delay,
        diagnostic_coverage_percent: diagnostic_coverage,
        recovery_seconds: state.recovery,
      )
    end

    private def direct_database_first(config : Config, duration : Int32, pause_start : Int32) : StrategyResult
      attempted = 0_i64
      committed = 0_i64
      published = 0_i64
      effects = 0_i64
      missing = 0_i64
      series = [] of FlowPoint
      pause_end = pause_start + config.relay_pause_seconds

      1.upto(duration) do |second|
        current_attempts = config.orders_per_second.to_i64
        database_failures =
          fraction_count(current_attempts, config.database_failure_percent, second, 173)
        current_committed = current_attempts - database_failures
        publish_failures =
          fraction_count(current_committed, config.publish_failure_percent, second, 311)
        current_published = current_committed - publish_failures
        attempted += current_attempts
        committed += current_committed
        published += current_published
        effects += current_published
        missing += publish_failures

        if sample_point?(second, duration, pause_start, pause_end)
          series << FlowPoint.new(
            second: second,
            database_commits: committed,
            broker_deliveries: published,
            consumer_effects: effects,
            inconsistency_events: missing,
            outbox_depth: 0_i64,
            oldest_outbox_age_seconds: 0,
            relay_paused: false,
          )
        end
      end

      state = StrategyState.new(
        attempted: attempted,
        committed: committed,
        published: published,
        effects: effects,
        missing: missing,
        phantom: 0_i64,
        duplicate_deliveries: 0_i64,
        duplicate_effects: 0_i64,
        pending: 0_i64,
        max_depth: 0_i64,
        max_age: 0,
        recovery: 0,
        series: series,
      )
      StrategyResult.new(
        key: "database_then_broker",
        name: "Database → broker",
        kicker: "THE ROW WON / THE EVENT LOST",
        description: "Commits the order, then publishes its event as a second independent write.",
        tradeoff: "A broker failure after commit leaves durable business state with no downstream notification.",
        semantics: "best-effort publish after database commit",
        color: "#ef6f52",
        recommended: false,
        metrics: metrics(state, duration, 0.0),
        series: series,
        ledger: ledger_for("database_then_broker", state, config),
      )
    end

    private def direct_broker_first(config : Config, duration : Int32, pause_start : Int32) : StrategyResult
      attempted = 0_i64
      committed = 0_i64
      published = 0_i64
      effects = 0_i64
      phantom = 0_i64
      series = [] of FlowPoint
      pause_end = pause_start + config.relay_pause_seconds

      1.upto(duration) do |second|
        current_attempts = config.orders_per_second.to_i64
        publish_failures =
          fraction_count(current_attempts, config.publish_failure_percent, second, 311)
        current_published = current_attempts - publish_failures
        database_failures =
          fraction_count(current_published, config.database_failure_percent, second, 173)
        current_committed = current_published - database_failures
        attempted += current_attempts
        published += current_published
        effects += current_published
        committed += current_committed
        phantom += database_failures

        if sample_point?(second, duration, pause_start, pause_end)
          series << FlowPoint.new(
            second: second,
            database_commits: committed,
            broker_deliveries: published,
            consumer_effects: effects,
            inconsistency_events: phantom,
            outbox_depth: 0_i64,
            oldest_outbox_age_seconds: 0,
            relay_paused: false,
          )
        end
      end

      state = StrategyState.new(
        attempted: attempted,
        committed: committed,
        published: published,
        effects: effects,
        missing: 0_i64,
        phantom: phantom,
        duplicate_deliveries: 0_i64,
        duplicate_effects: 0_i64,
        pending: 0_i64,
        max_depth: 0_i64,
        max_age: 0,
        recovery: 0,
        series: series,
      )
      StrategyResult.new(
        key: "broker_then_database",
        name: "Broker → database",
        kicker: "THE EVENT WON / THE ROW ROLLED BACK",
        description: "Publishes the event before attempting the database transaction.",
        tradeoff: "A rollback after publish creates a phantom order that downstream systems treat as real.",
        semantics: "best-effort database commit after event publish",
        color: "#d69a2d",
        recommended: false,
        metrics: metrics(state, duration, 0.0),
        series: series,
        ledger: ledger_for("broker_then_database", state, config),
      )
    end

    private def transactional_outbox(
      config : Config,
      duration : Int32,
      pause_start : Int32,
      deduplicate : Bool,
    ) : StrategyResult
      attempted = 0_i64
      committed = 0_i64
      published = 0_i64
      effects = 0_i64
      duplicate_deliveries = 0_i64
      duplicate_effects = 0_i64
      outbox_depth = 0_i64
      uncertain_rows = 0_i64
      oldest_age = 0
      max_depth = 0_i64
      max_age = 0
      recovery = 0
      recovered = false
      series = [] of FlowPoint
      pause_end = Math.min(duration, pause_start + config.relay_pause_seconds)
      dedupe_active = deduplicate && config.consumer_dedupe_minutes > 0
      effective_publish_failure =
        100.0 * (config.publish_failure_percent / 100.0) ** (config.publish_retries + 1)

      1.upto(duration) do |second|
        current_attempts = config.orders_per_second.to_i64
        database_failures =
          fraction_count(current_attempts, config.database_failure_percent, second, 173)
        current_committed = current_attempts - database_failures
        attempted += current_attempts
        committed += current_committed
        outbox_depth += current_committed

        paused = second >= pause_start && second < pause_end
        relay_tick = second % config.relay_interval_seconds == 0
        if relay_tick && !paused && outbox_depth > 0
          batch = Math.min(outbox_depth, config.relay_batch_size.to_i64)
          retry_rows = Math.min(batch, uncertain_rows)
          publish_failures =
            fraction_count(batch, effective_publish_failure, second, 311)
          successful = batch - publish_failures
          successful_retries = Math.min(retry_rows, successful)
          successful_new = successful - successful_retries
          retry_ack_loss =
            fraction_count(successful_retries, config.acknowledgement_loss_percent, second, 431)
          new_ack_loss =
            fraction_count(successful_new, config.acknowledgement_loss_percent, second, 557)
          confirmed_retries = successful_retries - retry_ack_loss
          confirmed_new = successful_new - new_ack_loss
          outbox_depth -= confirmed_retries + confirmed_new
          uncertain_rows = uncertain_rows - confirmed_retries + new_ack_loss
          published += successful
          duplicate_deliveries += successful_retries
          effects += dedupe_active ? successful_new : successful
          duplicate_effects += successful_retries unless dedupe_active
        end

        if outbox_depth > 0
          oldest_age = (outbox_depth.to_f / Math.max(1_i64, current_committed)).ceil.to_i
        else
          oldest_age = 0
        end
        max_depth = Math.max(max_depth, outbox_depth)
        max_age = Math.max(max_age, oldest_age)

        if !recovered && second >= pause_end && outbox_depth <= current_committed
          recovery = second - pause_end
          recovered = true
        end

        inconsistency = dedupe_active ? 0_i64 : duplicate_effects
        if sample_point?(second, duration, pause_start, pause_end)
          series << FlowPoint.new(
            second: second,
            database_commits: committed,
            broker_deliveries: published,
            consumer_effects: effects,
            inconsistency_events: inconsistency,
            outbox_depth: outbox_depth,
            oldest_outbox_age_seconds: oldest_age,
            relay_paused: paused,
          )
        end
      end

      recovery = duration - pause_end unless recovered
      state = StrategyState.new(
        attempted: attempted,
        committed: committed,
        published: published,
        effects: effects,
        missing: 0_i64,
        phantom: 0_i64,
        duplicate_deliveries: duplicate_deliveries,
        duplicate_effects: duplicate_effects,
        pending: outbox_depth,
        max_depth: max_depth,
        max_age: max_age,
        recovery: recovery,
        series: series,
      )

      if deduplicate
        StrategyResult.new(
          key: "observable_outbox",
          name: "Observable outbox + dedupe",
          kicker: "ONE COMMIT / TRACEABLE HANDOFF",
          description: "Commits order and outbox row atomically, then deduplicates relay retries at the consumer.",
          tradeoff: "Delivery remains eventual, but backlog age, attempts, and consumer outcomes expose every state transition.",
          semantics: "atomic outbox + at-least-once relay + idempotent consumer",
          color: "#2aa98f",
          recommended: true,
          metrics: metrics(state, config.alert_age_seconds, 100.0),
          series: series,
          ledger: ledger_for("observable_outbox", state, config),
        )
      else
        StrategyResult.new(
          key: "unguarded_outbox",
          name: "Outbox, unguarded consumer",
          kicker: "AT LEAST ONCE BECAME TWICE",
          description: "Commits an outbox row atomically and retries uncertain broker acknowledgements.",
          tradeoff: "No event is orphaned, but retry delivery repeats downstream side effects without consumer deduplication.",
          semantics: "atomic outbox + at-least-once relay",
          color: "#7767c7",
          recommended: false,
          metrics: metrics(state, config.alert_age_seconds * 3, 55.0),
          series: series,
          ledger: ledger_for("unguarded_outbox", state, config),
        )
      end
    end

    private def ledger_for(key : String, state : StrategyState, config : Config) : Array(LedgerEntry)
      Array.new(12) do |index|
        sequence = index + 1
        order_id = "ord-#{(84_200 + sequence).to_s.rjust(6, '0')}"
        key_seed = key.bytes.reduce(0_i64) { |sum, byte| sum + byte }
        trace = "%032x" % (sequence.to_i64 * 2_654_435_761_i64 + key_seed)

        case key
        when "database_then_broker"
          lost = sequence % 5 == 0
          LedgerEntry.new(
            order_id: order_id,
            database: "committed",
            outbox: "none",
            publish_attempts: 1,
            broker_deliveries: lost ? 0 : 1,
            consumer_effects: lost ? 0 : 1,
            state: lost ? "missing event" : "matched",
            trace_id: trace,
          )
        when "broker_then_database"
          phantom = sequence % 6 == 0
          LedgerEntry.new(
            order_id: order_id,
            database: phantom ? "rolled back" : "committed",
            outbox: "none",
            publish_attempts: 1,
            broker_deliveries: 1,
            consumer_effects: 1,
            state: phantom ? "phantom event" : "matched",
            trace_id: trace,
          )
        when "unguarded_outbox"
          duplicate = sequence % 4 == 0
          LedgerEntry.new(
            order_id: order_id,
            database: "committed",
            outbox: "committed / relayed",
            publish_attempts: duplicate ? Math.min(2, config.publish_retries + 1) : 1,
            broker_deliveries: duplicate ? 2 : 1,
            consumer_effects: duplicate ? 2 : 1,
            state: duplicate ? "duplicate effect" : "matched",
            trace_id: trace,
          )
        else
          dedupe_hit = sequence % 4 == 0
          LedgerEntry.new(
            order_id: order_id,
            database: "committed",
            outbox: "committed / relayed",
            publish_attempts: dedupe_hit ? Math.min(2, config.publish_retries + 1) : 1,
            broker_deliveries: dedupe_hit ? 2 : 1,
            consumer_effects: 1,
            state: dedupe_hit ? "duplicate suppressed" : "matched",
            trace_id: trace,
          )
        end
      end
    end
  end
end
