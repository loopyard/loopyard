defmodule LoopyardWeb.UI.Devices do
  @moduledoc """
  A device in words and pictures, the same wherever one is shown (Home,
  Devices, a person, the device itself): what it is, what it uses, and how
  it reaches this Loopyard.
  """
  use Phoenix.Component

  @doc "Its kind, as a picture: `:phone`, `:tablet` or `:laptop`."
  def icon(%{kind: "phone"}), do: :phone
  def icon(%{kind: "tablet"}), do: :tablet
  def icon(%{name: name}) when is_binary(name), do: icon_of(name)
  def icon(_), do: :laptop

  defp icon_of(name) do
    cond do
      name =~ ~r/iphone|android phone/i -> :phone
      name =~ ~r/ipad|tablet/i -> :tablet
      true -> :laptop
    end
  end

  @doc ~s(What it is: "Safari on iPhone" is "iPhone"; a name of the person's own is kept whole.)
  def what(%{name: name}), do: what(name)

  def what(name) when is_binary(name) do
    case String.split(name, " on ", parts: 2) do
      [_with, thing] -> thing
      [whole] -> whole
    end
  end

  def what(_), do: "Device"

  @doc ~s(What it uses to reach Loopyard: "Loopyard app", "Safari", or nil when its name does not say.)
  def uses(%{name: name}) when is_binary(name) do
    case String.split(name, " on ", parts: 2) do
      [with, _thing] -> with
      _ -> nil
    end
  end

  def uses(_), do: nil

  @doc """
  How it reaches this Loopyard, from where it last came from (`last_ip`):
  `{:relay, words}`, `{:direct, words}` or `{:here, words}`; nil when unknown.
  """
  def route(%{last_ip: ip}), do: route(ip)
  def route("relay"), do: {:relay, "Through the relay"}
  def route(ip) when ip in ["127.0.0.1", "::1"], do: {:here, "On this computer"}

  def route(ip) when is_binary(ip) do
    case Loopyard.Connect.kind(ip) do
      "Tailscale" -> {:direct, "Direct, over Tailscale"}
      _ -> {:direct, "Direct, on your network"}
    end
  end

  def route(_), do: nil

  @doc "When it was last here, in a few words."
  def seen(nil), do: "Not yet"

  def seen(at) do
    case div(Loopyard.now() - at, 60_000) do
      minutes when minutes < 2 -> "Just now"
      minutes when minutes < 60 -> "#{minutes} min ago"
      minutes when minutes < 60 * 48 -> "#{div(minutes, 60)} h ago"
      minutes -> "#{div(minutes, 60 * 24)} days ago"
    end
  end

  @doc ~s(A day, as a person says it: "11 Dec 2026".)
  def day(nil), do: "–"

  def day(ms) when is_integer(ms) do
    {date, _time} = :calendar.system_time_to_local_time(ms, :millisecond)
    date |> Date.from_erl!() |> Calendar.strftime("%-d %b %Y")
  end
end
