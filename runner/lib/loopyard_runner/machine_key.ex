defmodule LoopyardRunner.MachineKey do
  @moduledoc """
  This machine's own key, which the server knows it by, as the runner knows
  the server by the server's (`Loopyard.Pin`).

  Made on the machine the first time it joins, and kept in the runner's
  folder (`machine.pem`, owner-only). The private half never leaves: the
  runner shows the certificate for it in the TLS handshake of its link,
  which proves it holds the key, and the server looks the key's pin up
  among its machines. So nothing that would let someone else in as this
  machine is ever sent, typed or kept anywhere but here.

  The certificate is made with `Tether.Authority` from a root nobody keeps:
  only the key in it is checked, never who signed it.
  """

  @file_name "machine.pem"

  @doc "Where the key is kept."
  def file, do: Path.join(LoopyardRunner.state_dir(), @file_name)

  @doc "Whether this machine has a key yet."
  def exists?, do: File.regular?(file())

  @doc """
  The key, made and kept first if there is none: `%{certificate:, key:}`,
  the certificate DER and the private key as `:ssl` takes it
  (`{:ECPrivateKey, der}`).
  """
  def ensure do
    case read() do
      {:ok, identity} -> identity
      :error -> make()
    end
  end

  @doc "The key as kept, or `:error` when there is none or it cannot be read."
  def read do
    with {:ok, pem} <- File.read(file()),
         {:ok, %{certificate: certificate, key: key}} <- Tether.Authority.from_pem(pem) do
      {:ok, %{certificate: certificate, key: key}}
    else
      _ -> :error
    end
  end

  @doc "What `:ssl` shows the server: this machine's certificate and the key it is for."
  def certs_keys(%{certificate: certificate, key: key}),
    do: [%{cert: certificate, key: {:ECPrivateKey, key}}]

  @doc "The pin the server knows this machine by."
  def pin(%{certificate: certificate}), do: Loopyard.Pin.of_cert(certificate)

  defp make do
    root = Tether.Authority.new("loopyard machine")
    identity = Tether.Authority.issue(root, "loopyard machine", :client, days: :never)
    dir = Path.dirname(file())
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)
    # Written beside it and moved into place, owner-only from the first byte.
    part = file() <> ".part"
    File.write!(part, "")
    File.chmod!(part, 0o600)
    File.write!(part, Tether.Authority.to_pem(identity))
    File.rename!(part, file())
    %{certificate: identity.certificate, key: identity.key}
  end
end
