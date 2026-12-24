defmodule LoopyardLink.MachineKey do
  @moduledoc """
  This machine's own key, which the server knows it by, as the machine
  knows the server by the server's (`Loopyard.Pin`).

  Made on the machine the first time it joins, and kept in its folder
  (`machine.pem`, owner-only). The private half never leaves: the machine
  shows the certificate for it in the TLS handshake of its links, which
  proves it holds the key, and the server looks the key's pin up among its
  machines. Nothing that would let someone else in as this machine is ever
  sent, typed or kept anywhere but here.

  The certificate is made with `Tether.Authority` from a root nobody keeps:
  only the key in it is checked, never who signed it. The link layer owns
  it; the runner reads and makes it through here (`LoopyardRunner.MachineKey`).
  """

  @file_name "machine.pem"

  @doc "Where the key is kept in `dir`."
  def file(dir), do: Path.join(dir, @file_name)

  @doc "The key in `dir`, or `:error` when there is none or it cannot be read."
  def read(dir) do
    with {:ok, pem} <- File.read(file(dir)),
         {:ok, %{certificate: certificate, key: key}} <- Tether.Authority.from_pem(pem) do
      {:ok, %{certificate: certificate, key: key}}
    else
      _ -> :error
    end
  end

  @doc """
  The key in `dir`, made and kept first if there is none: `%{certificate:,
  key:}`, the certificate DER and the private key as `:ssl` takes it.
  """
  def ensure(dir) do
    case read(dir) do
      {:ok, identity} -> identity
      :error -> make(dir)
    end
  end

  @doc "What `:ssl` shows the server: this machine's certificate and its key."
  def certs_keys(%{certificate: certificate, key: key}),
    do: [%{cert: certificate, key: {:ECPrivateKey, key}}]

  @doc "The pin the server knows this machine by."
  def pin(%{certificate: certificate}), do: Loopyard.Pin.of_cert(certificate)

  defp make(dir) do
    root = Tether.Authority.new("loopyard machine")
    identity = Tether.Authority.issue(root, "loopyard machine", :client, days: :never)

    # Never over one that is there: two processes making a key at once
    # (a kernel and its runner did, 2026-12-20) would otherwise each hold
    # one, and the server would know only one of them. The second reads
    # the first's.
    case Keel.Store.create_private(file(dir), Tether.Authority.to_pem(identity)) do
      :ok ->
        %{certificate: identity.certificate, key: identity.key}

      {:error, :eexist} ->
        case read(dir) do
          {:ok, identity} -> identity
          :error -> raise "the machine's key file is there but cannot be read"
        end
    end
  end
end
