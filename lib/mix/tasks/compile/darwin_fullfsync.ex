defmodule Mix.Tasks.Compile.DarwinFullfsync do
  @moduledoc """
  Compiles `c_src/darwin_fullfsync.c` into the Mix build app directory on Darwin
  when a C compiler (`cc`) is available.

  Builds into `_build/<env>/lib/ash_pplan/darwin_fullfsync` (never `priv/`) so no
  compiled Mach-O binary pollutes `priv/` or Hex package tarballs.
  """

  use Mix.Task.Compiler

  @source "c_src/darwin_fullfsync.c"

  @impl Mix.Task.Compiler
  def run(_args) do
    case :os.type() do
      {:unix, :darwin} ->
        compile_on_darwin()

      _other_os ->
        {:noop, []}
    end
  end

  defp compile_on_darwin do
    case File.regular?(@source) do
      true ->
        compile_with_cc()

      false ->
        {:noop, []}
    end
  end

  defp compile_with_cc do
    case System.find_executable("cc") do
      cc when is_binary(cc) ->
        target = Path.join(Mix.Project.app_path(), "darwin_fullfsync")

        if stale?(@source, target) do
          File.mkdir_p!(Path.dirname(target))

          case System.cmd(cc, ["-O2", "-Wall", "-Wextra", "-o", target, @source],
                 stderr_to_stdout: true
               ) do
            {_, 0} ->
              {:ok, []}

            {output, code} ->
              Mix.raise("darwin_fullfsync compile failed (#{code}): #{String.trim(output)}")
          end
        else
          {:noop, []}
        end

      nil ->
        {:noop, []}
    end
  end

  defp stale?(source, target) do
    not File.regular?(target) or
      File.stat!(source, time: :posix).mtime > File.stat!(target, time: :posix).mtime
  end
end
