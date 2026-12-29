defmodule Loopyard.VitalsTest do
  # The store alone, with its own clock and machine names no other test uses.
  use ExUnit.Case, async: true

  alias Loopyard.Vitals

  @minute 60_000

  setup do
    n = System.unique_integer([:positive])
    {:ok, m: "vitals-m-#{n}", a: "vitals-a-#{n}", b: "vitals-b-#{n}"}
  end

  defp proc(agent, fields \\ %{}) do
    Map.merge(
      %{
        "id" => "#{agent}.1",
        "os_pid" => 4242,
        "exited" => false,
        "tree_cpu" => 12.0,
        "tree_rss_kb" => 491_520,
        "tree_procs" => 4,
        "rss_kb" => 204_800
      },
      fields
    )
  end

  defp report(procs, fields \\ %{}) do
    Map.merge(
      %{
        "load" => [2.0, 1.5, 1.0],
        "cpus" => 10,
        "cpu" => 150.0,
        "mem_total_kb" => 16_000_000,
        "mem_used_kb" => 10_000_000,
        "mem_available_kb" => 6_000_000,
        "disk_total_kb" => 1_000_000_000,
        "disk_free_kb" => 400_000_000,
        "procs" => procs
      },
      fields
    )
  end

  # Casts are taken in order; a call behind them means they are done.
  defp record(m, report, at) do
    Vitals.record(m, report, at)
    :sys.get_state(Vitals)
  end

  test "a core is overloaded only when held high for five minutes, never by a peak or the sum",
       ctx do
    start = 60 * @minute
    at = fn i -> start + i * 10_000 end
    # Core 0 held at 97%, core 1 quiet with one moment at 100%, core 2 quiet.
    for i <- 0..30 do
      cores = [97, if(i == 25, do: 100, else: 10), 5]
      record(ctx.m, report([], %{"per_cpu" => cores}), at.(i))

      # Not five minutes yet: nothing is judged held.
      if i < 29, do: assert(%{held_per_cpu: nil} = Vitals.machine(ctx.m))
    end

    # The machine's CPU is the cores' sum, not the processes' (150).
    assert %{per_cpu: [97, 10, 5], held_per_cpu: [97, held, 5], cpu: 112.0} =
             Vitals.machine(ctx.m)

    assert held < 20
    assert Vitals.overloaded?(97)
    refute Vitals.overloaded?(held)
    refute Vitals.overloaded?(nil)

    # A runner that does not measure cores says nothing about them.
    record(ctx.b, report([]), at.(0))
    assert %{per_cpu: nil, held_per_cpu: nil} = Vitals.machine(ctx.b)
  end

  test "a report gives the machine's figures, its headroom and each agent's", ctx do
    record(ctx.m, report([proc(ctx.a)]), 1_000)

    assert %{
             id: m,
             at: 1_000,
             cpus: 10,
             load: 2.0,
             cpu: 150.0,
             mem_total_kb: 16_000_000,
             mem_available_kb: 6_000_000,
             headroom: %{cpus: 8.5, mem_kb: 6_000_000},
             agents: [a],
             disk_total_kb: 1_000_000_000,
             disk_free_kb: 400_000_000,
             history: [
               %{
                 at: 1_000,
                 cpu: 150.0,
                 load: 2.0,
                 mem_used_kb: 10_000_000,
                 disk_used_kb: 600_000_000
               }
             ]
           } = Vitals.machine(ctx.m)

    assert m == ctx.m and a == ctx.a

    assert %{
             machine: ^m,
             proc: proc,
             now: true,
             cpu: 12.0,
             rss_kb: 491_520,
             procs: 4,
             history: [%{at: 1_000, cpu: 12.0, rss_kb: 491_520}]
           } = Vitals.agent(ctx.a)

    assert proc == ctx.a <> ".1"
    assert ctx.m in Enum.map(Vitals.machines(), & &1.id)
  end

  test "history is kept for half an hour, oldest first", ctx do
    for minute <- 0..40 do
      record(ctx.m, report([proc(ctx.a, %{"tree_cpu" => minute * 1.0})]), minute * @minute)
    end

    history = Vitals.agent(ctx.a).history
    assert hd(history).at == 10 * @minute
    assert List.last(history).cpu == 40.0
    assert length(history) == 31
    assert length(Vitals.machine(ctx.m).history) == 31
  end

  test "an agent that stops keeps its history, no longer now, until it ages out", ctx do
    record(ctx.m, report([proc(ctx.a), proc(ctx.b)]), 0)
    record(ctx.m, report([proc(ctx.a), proc(ctx.b, %{"exited" => true})]), @minute)

    assert %{now: false, history: [_]} = Vitals.agent(ctx.b)
    assert %{now: true, history: [_, _]} = Vitals.agent(ctx.a)
    assert Vitals.machine(ctx.m).agents == [ctx.a]

    record(ctx.m, report([proc(ctx.a)]), 31 * @minute)
    assert Vitals.agent(ctx.b) == nil
  end

  test "impossible CPU readings stay out of machine and agent history", ctx do
    record(ctx.m, report([proc(ctx.a, %{"tree_cpu" => 16_000})], %{"cpu" => 11_494_220}), 0)
    assert %{cpu: nil, history: [%{cpu: nil}], headroom: %{cpus: 8.0}} = Vitals.machine(ctx.m)
    assert %{cpu: nil, history: [%{cpu: nil}]} = Vitals.agent(ctx.a)
    record(ctx.m, report([proc(ctx.a, %{"tree_cpu" => 400})], %{"cpu" => 1000}), 1)
    assert Vitals.machine(ctx.m).cpu == 1000.0
    assert Vitals.agent(ctx.a).cpu == 400.0
  end

  test "an older runner's report: no CPU measure, no cpus, no available memory", ctx do
    old = %{
      "load" => [3.0],
      "mem_total_kb" => 1_000,
      "mem_used_kb" => 600,
      "procs" => [%{"id" => ctx.a <> ".2", "exited" => false, "rss_kb" => 50}]
    }

    record(ctx.m, old, 0)

    assert %{cpus: nil, cpu: nil, mem_available_kb: 400, headroom: %{cpus: nil, mem_kb: 400}} =
             Vitals.machine(ctx.m)

    assert %{cpu: nil, rss_kb: 50, procs: nil} = Vitals.agent(ctx.a)

    # With cpus but no CPU measure, the load stands in for it.
    record(ctx.m, Map.put(old, "cpus", 8), 1)
    assert Vitals.machine(ctx.m).headroom.cpus == 5.0
  end

  test "an agent that moves machine starts its history again", ctx do
    other = ctx.m <> "-other"
    record(ctx.m, report([proc(ctx.a)]), 0)
    record(other, report([proc(ctx.a)]), 1)
    assert %{machine: ^other, history: [%{at: 1}]} = Vitals.agent(ctx.a)
  end

  test "each report is said once, and a forgotten machine is gone", ctx do
    Vitals.subscribe()
    m = ctx.m
    record(m, report([proc(ctx.a)]), 0)
    assert_receive {:vitals, ^m}
    refute_receive {:vitals, ^m}, 50

    Vitals.forget(m)
    :sys.get_state(Vitals)
    assert Vitals.machine(m) == nil
    assert Vitals.agent(ctx.a) == nil
  end

  test "a small disk that is mostly empty is not running out" do
    gb = 1_048_576
    assert Vitals.disk_tone(%{disk_total_kb: 8 * gb, disk_free_kb: 7 * gb}) == nil
    assert Vitals.disk_tone(%{disk_total_kb: 8 * gb, disk_free_kb: 3 * gb}) == :bad
    assert Vitals.disk_tone(%{disk_total_kb: 500 * gb, disk_free_kb: 15 * gb}) == :bad
  end
end
