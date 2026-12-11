defmodule Przma.Chat.BufferReadTest do
  use ExUnit.Case, async: true

  alias Przma.Chat.Buffer

  # A chat read looks at the write queue before and after reading Lance.
  # If a queued row vanished in between, the Flusher moved it into Lance
  # during our read, so Lance must be read again (else: "not_found").

  test "no queued rows before -> nothing was flushed" do
    refute Buffer.flushed_between?([], [])
    refute Buffer.flushed_between?([], [7, 8])
  end

  test "same rows before and after -> nothing was flushed" do
    refute Buffer.flushed_between?([1, 2], [1, 2])
  end

  test "new rows arrived meanwhile -> still nothing flushed" do
    refute Buffer.flushed_between?([1, 2], [1, 2, 3])
  end

  test "a row seen before is gone after -> it was flushed, read Lance again" do
    assert Buffer.flushed_between?([1, 2], [])
    assert Buffer.flushed_between?([1, 2], [2, 3])
  end
end
