require "spec"
require "../src/model"

describe DualWriteGap::Simulation do
  it "compares four strategies over the same workload" do
    result = DualWriteGap::Simulation.run
    result.strategies.size.should eq(4)
    result.strategies.last.recommended.should be_true
  end

  it "exposes both directions of the dual-write gap" do
    result = DualWriteGap::Simulation.run
    database_first = result.strategies.find!(&.key.==("database_then_broker"))
    broker_first = result.strategies.find!(&.key.==("broker_then_database"))
    database_first.metrics.missing_events.should be > 0
    database_first.metrics.phantom_events.should eq(0)
    broker_first.metrics.phantom_events.should be > 0
    broker_first.metrics.missing_events.should eq(0)
  end

  it "shows why outbox delivery needs consumer deduplication" do
    result = DualWriteGap::Simulation.run
    unguarded = result.strategies.find!(&.key.==("unguarded_outbox"))
    observable = result.strategies.find!(&.key.==("observable_outbox"))
    unguarded.metrics.duplicate_deliveries.should be > 0
    unguarded.metrics.duplicate_effects.should be > 0
    observable.metrics.duplicate_deliveries.should be > 0
    observable.metrics.duplicate_effects.should eq(0)
    observable.metrics.missing_events.should eq(0)
    observable.metrics.phantom_events.should eq(0)
    observable.metrics.event_fidelity_percent.should eq(100.0)
  end

  it "uses relay retries and the configured dedupe window" do
    no_retry = DualWriteGap::Simulation.run(
      DualWriteGap::Config.new(publish_retries: 0)
    ).strategies.find!(&.key.==("observable_outbox"))
    retried = DualWriteGap::Simulation.run(
      DualWriteGap::Config.new(publish_retries: 3)
    ).strategies.find!(&.key.==("observable_outbox"))
    no_retry.metrics.pending_outbox_rows.should be > retried.metrics.pending_outbox_rows

    no_dedupe = DualWriteGap::Simulation.run(
      DualWriteGap::Config.new(consumer_dedupe_minutes: 0)
    ).strategies.find!(&.key.==("observable_outbox"))
    no_dedupe.metrics.duplicate_effects.should be > 0
  end

  it "becomes exact when every failure source is removed" do
    config = DualWriteGap::Config.new(
      database_failure_percent: 0.0,
      publish_failure_percent: 0.0,
      acknowledgement_loss_percent: 0.0,
      relay_pause_seconds: 0,
    )
    result = DualWriteGap::Simulation.run(config)
    result.strategies.each do |strategy|
      strategy.metrics.missing_events.should eq(0)
      strategy.metrics.phantom_events.should eq(0)
      strategy.metrics.duplicate_effects.should eq(0)
    end
  end

  it "clamps untrusted query input" do
    params = HTTP::Params.parse(
      "orders_per_second=-1&minutes=999&database_failure_percent=999&" \
      "publish_failure_percent=-5&relay_batch_size=999999&relay_interval_seconds=0&" \
      "consumer_dedupe_minutes=999999&publish_retries=-4&alert_age_seconds=0"
    )
    config = DualWriteGap::Config.from_query(params)
    config.orders_per_second.should eq(1)
    config.minutes.should eq(60)
    config.database_failure_percent.should eq(30.0)
    config.publish_failure_percent.should eq(0.0)
    config.relay_batch_size.should eq(5_000)
    config.relay_interval_seconds.should eq(1)
    config.consumer_dedupe_minutes.should eq(1_440)
    config.publish_retries.should eq(0)
    config.alert_age_seconds.should eq(1)
  end

  it "rejects non-finite floating-point query input" do
    config = DualWriteGap::Config.from_query(
      HTTP::Params.parse(
        "database_failure_percent=NaN&publish_failure_percent=Infinity&" \
        "acknowledgement_loss_percent=-Infinity"
      )
    )
    config.database_failure_percent.should eq(2.0)
    config.publish_failure_percent.should eq(5.0)
    config.acknowledgement_loss_percent.should eq(3.0)
  end

  it "serializes finite, structured JSON" do
    json = DualWriteGap::Simulation.run.to_json
    parsed = JSON.parse(json)
    parsed["strategies"].as_a.size.should eq(4)
    json.should_not contain("NaN")
    json.should_not contain("Infinity")
  end
end
