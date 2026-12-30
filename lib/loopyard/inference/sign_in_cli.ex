defmodule Loopyard.Inference.SignInCLI do
  @moduledoc """
  Prepare an installed command for a browser sign-in. Each provider owns
  the exchange and parser. A CLI gets an empty working directory, private
  configuration and no credentials inherited from Loopyard's launcher.
  """

  alias LoopyardRunner.{OS, Tools}

  # The caller traps exits. Both the result and any abnormal exit belong
  # to this specific install, even after cancellation and a new attempt.
  def install(kind, ensure \\ &Tools.ensure/3) do
    owner = self()

    {:ok, pid} =
      Task.start_link(fn ->
        result = ensure.(kind, nil, fn _ -> :ok end)
        send(owner, {:installed, self(), result})
      end)

    pid
  end

  # Keep the host's network configuration for proxies and enterprise CAs.
  @keep ~w(USER LOGNAME LANG LC_ALL SHELL TMPDIR TERM
           HTTP_PROXY HTTPS_PROXY ALL_PROXY NO_PROXY http_proxy https_proxy all_proxy no_proxy
           SSL_CERT_FILE SSL_CERT_DIR NODE_EXTRA_CA_CERTS)

  # `home` is a folder already made for it, with a sign-in in it; without
  # one it gets an empty folder of its own.
  def open(exe, args, config_var, vars \\ %{}, home \\ nil) do
    made = home || Path.join(System.tmp_dir!(), "loopyard-sign-in-#{Loopyard.new_id()}")

    with :ok <- if(home, do: :ok, else: File.mkdir(made)) do
      home = made

      try do
        File.chmod!(home, 0o700)

        env =
          Map.merge(vars, %{
            "PATH" => OS.path(),
            "HOME" => home,
            config_var => home,
            "BROWSER" => System.find_executable("true") || "/usr/bin/true"
          })

        unset =
          for key <- Map.keys(System.get_env()),
              key not in @keep,
              not Map.has_key?(env, key),
              do: {String.to_charlist(key), false}

        values = for {k, v} <- env, do: {String.to_charlist(k), String.to_charlist(v)}

        port =
          Port.open({:spawn_executable, exe}, [
            :binary,
            :exit_status,
            :stderr_to_stdout,
            cd: home,
            args: args,
            env: unset ++ values
          ])

        {:ok, port, home}
      rescue
        _ ->
          File.rm_rf(home)
          :error
      end
    else
      _ -> :error
    end
  end

  def stop(%{installer: installer, timer: timer, port: port, home: home}) do
    if installer, do: Process.exit(installer, :kill)
    if timer, do: Process.cancel_timer(timer)

    if port do
      # The macOS script wrapper may have a child still waiting for input.
      # Never signal a PID after receiving its exit status.
      with {:os_pid, pid} <- Port.info(port, :os_pid) do
        if pkill = System.find_executable("pkill"),
          do: System.cmd(pkill, ["-P", Integer.to_string(pid)], stderr_to_stdout: true)

        OS.signal("TERM", [pid])
      end

      if Port.info(port), do: Port.close(port)
    end
  rescue
    ArgumentError -> :ok
  after
    if home, do: File.rm_rf(home)
  end

  # Terminal output can split a code or token anywhere. Never log fragments,
  # even in a crash report.
  def redact(status) do
    status
    |> Map.replace(:log, [])
    |> Map.replace(:message, "[private]")
    |> Map.update(:state, nil, &Map.take(&1, [:phase]))
  end
end
