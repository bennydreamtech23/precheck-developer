defmodule PrecheckTest do
  use ExUnit.Case

  describe "Precheck.Native" do
    test "scan_secrets detects AWS keys" do
      content = """
      config = {
        aws_key: "AKIAIOSFODNN7EXAMPLE"
      }
      """

      results = Precheck.Native.scan_secrets(content, "test.ex")
      assert length(results) == 1
      assert hd(results).pattern == "AWS Access Key"
    end

    test "scan_secrets detects hardcoded passwords" do
      content = ~s(password = "super_secret_123")

      results = Precheck.Native.scan_secrets(content, "config.ex")
      assert length(results) == 1
      assert hd(results).pattern == "Hardcoded Password"
    end

    test "scan_secrets returns empty for clean code" do
      content = """
      defmodule Clean do
        def hello, do: :world
      end
      """

      results = Precheck.Native.scan_secrets(content, "clean.ex")
      assert Enum.empty?(results)
    end

    test "list_checks returns available checks" do
      checks = Precheck.Native.list_checks()
      assert "secrets" in checks
    end
  end

  describe "precheck scripts" do
    @describetag :tmp_dir
    @scanner Path.expand("../scripts/check_secret.sh", __DIR__)

    setup %{tmp_dir: dir} do
      on_exit(fn -> File.rm_rf!(dir) end)
      {_, 0} = System.cmd("git", ["init", "--quiet"], cd: dir)
      :ok
    end

    test "ignored sensitive files alone do not fail a scan", %{tmp_dir: dir} do
      File.write!(Path.join(dir, ".gitignore"), "*.key\n")
      File.touch!(Path.join(dir, "ignored.key"))

      assert {output, 0} = System.cmd("bash", [@scanner], cd: dir)
      assert output =~ "properly ignored"
      assert output =~ "Security scan passed"
    end

    test "counts both matched lines and unignored files without revealing values", %{tmp_dir: dir} do
      File.write!(Path.join(dir, ".gitignore"), "!sample.key\n")
      File.touch!(Path.join(dir, "sample.key"))
      File.write!(Path.join(dir, "example.txt"), "password = " <> inspect("dummy_value"))

      assert {output, 1} = System.cmd("bash", [@scanner], cd: dir)
      assert output =~ "Found 2 potential security issues"
      refute output =~ "dummy_value"
      refute File.read!(Path.join(dir, "secrets_scan_report.txt")) =~ "dummy_value"
    end

    test "detects updates and required variables even with long output", %{tmp_dir: dir} do
      File.mkdir!(Path.join(dir, "config"))
      config = String.duplicate(~s|System.get_env("APP_SETTING") # required!| <> "\n", 10_000)
      File.write!(Path.join(dir, "config/runtime.exs"), config)

      # Keep the script's Mix checks local and avoid recursively running this suite.
      runner = ~S"""
      mix() {
        if [[ $1 == hex.outdated ]]; then cat outdated.txt; fi
      }
      source "$1"
      """

      script = Path.expand("../scripts/elixir_precheck.sh", __DIR__)
      env = [{"GITHUB_ACTIONS", "false"}, {"PRECHECK_COVERAGE_THRESHOLD", "80"}]

      for {result, expected} <- [
            {"Update available", "failed"},
            {"All dependencies up to date", "passed"}
          ] do
        File.write!(
          Path.join(dir, "outdated.txt"),
          result <> "\n" <> String.duplicate("minor\n", 60_000)
        )

        assert {output, 0} = System.cmd("bash", ["-c", runner, "bash", script], cd: dir, env: env)
        assert output =~ "APP_SETTING (MISSING)"
        assert output =~ "Outdated dependencies #{expected}"
      end
    end
  end
end
