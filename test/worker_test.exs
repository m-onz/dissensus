defmodule Dissensus.WorkerTest do
  use ExUnit.Case, async: true

  alias Dissensus.{Worker, TestCase}

  # The minimized re-run can flip non-divergent on a transient. The fallback rule
  # must keep the minimized finding only when its re-run still diverges, and
  # otherwise record the original (known-divergent) finding — never a stale,
  # single-group result.
  describe "pick_recorded/3 (post-minimize fallback)" do
    setup do
      original = {%TestCase{strategy: :precompile, method: "eth_call", params: ["a"]}, :original_result}
      minimized = {%TestCase{strategy: :minimized, method: "eth_call", params: ["b"]}, :minimized_result}
      %{original: original, minimized: minimized}
    end

    test "keeps the minimized finding when its re-run still diverges", ctx do
      assert Worker.pick_recorded(ctx.original, ctx.minimized, true) == ctx.minimized
    end

    test "falls back to the original finding when the re-run no longer diverges", ctx do
      assert Worker.pick_recorded(ctx.original, ctx.minimized, false) == ctx.original
    end
  end
end
