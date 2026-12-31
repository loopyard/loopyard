defmodule LoopyardWeb.AlertsController do
  @moduledoc """
  The app saying where alerts to the device it is on go (`Notices` in
  app.js): on every start, since that can change under it. Answered with
  which of them still stand (`keep`), so the rest leave its lock screen,
  and whether this device was told to have them (`wanted`).

      POST /alerts/device  {"address": {"token", "key", "env"}} | {"off": true} | {}
      200                  {"wanted": bool, "keep": [id], "server": pin}
  """
  use LoopyardWeb, :controller

  alias Loopyard.{Alerts, People, ServerKey}
  alias Loopyard.Alerts.Push

  def device(conn, params) do
    device = conn.assigns.device

    case params do
      %{"off" => true} -> answer(conn, People.push_to(device.id, nil))
      %{"address" => said} -> address(conn, device, Push.address(said))
      _ -> answer(conn, {:ok, device})
    end
  end

  # Nothing is written when nothing changed: this is every start of the app.
  defp address(conn, %{push: same} = device, {:ok, same}), do: answer(conn, {:ok, device})
  defp address(conn, device, {:ok, new}), do: answer(conn, People.push_to(device.id, new))
  defp address(conn, _device, :error), do: conn |> put_status(422) |> json(%{error: "address"})

  defp answer(conn, {:ok, device}) do
    json(conn, %{
      wanted: device.push != nil,
      keep: Alerts.told(device.person_id),
      server: ServerKey.pin()
    })
  end

  # Signed out a moment ago.
  defp answer(conn, :error), do: conn |> put_status(410) |> json(%{error: "device"})
end
