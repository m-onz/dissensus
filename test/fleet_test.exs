defmodule Dissensus.FleetTest do
  use ExUnit.Case, async: false

  alias Dissensus.Fleet

  # `1..n` counts *down* when n < 1, so an unguarded `start_workers/2` would start
  # a worker for n == 0. Zero/negative must explicitly start none.
  test "start_workers/2 starts none for zero" do
    assert Fleet.start_workers(0) == []
  end

  test "start_workers/2 starts none for a negative count" do
    assert Fleet.start_workers(-3) == []
  end
end
