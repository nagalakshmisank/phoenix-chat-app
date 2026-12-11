defmodule Przma.Calendar.ValidateTest do
  use ExUnit.Case, async: true

  alias Przma.Calendar.Validate

  describe "color/1 – hexadecimal #RRGGBB only" do
    test "valid hex is accepted and stored upper-case" do
      assert Validate.color("#1565c0") == {:ok, "#1565C0"}
      assert Validate.color(" #00FF00 ") == {:ok, "#00FF00"}
    end

    test "nil means not sent" do
      assert Validate.color(nil) == {:ok, nil}
    end

    test "names, short codes and wrong characters are refused" do
      for bad <- ["blue", "#FFF", "1565C0", "#1565C0FF", "#GGGGGG", "", 123] do
        assert Validate.color(bad) == {:error, :invalid_color}, "expected #{inspect(bad)} to be refused"
      end
    end
  end

  describe "schedule_type/1" do
    test "known types, any case" do
      assert Validate.schedule_type("Meeting") == {:ok, "meeting"}
      assert Validate.schedule_type("birthday") == {:ok, "birthday"}
    end

    test "unknown type is refused, nil is allowed" do
      assert Validate.schedule_type("party") == {:error, :invalid_schedule_type}
      assert Validate.schedule_type(nil) == {:ok, nil}
    end

    test "the list offered to the app contains meeting and other" do
      assert "meeting" in Validate.schedule_types()
      assert "other" in Validate.schedule_types()
    end
  end
end
