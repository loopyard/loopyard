defmodule LoopyardWeb.JoinController do
  @moduledoc """
  Getting in by a link that works once (`Loopyard.Links`).

  Opening the link shows what it is for and uses nothing up: the first
  person setting the server up, someone invited, or another device for
  someone already here. Only pressing the page's button redeems it. That
  makes the person (asking their name, the one time it is asked) or just
  the device, and gives this browser the device's secret in its session.
  """
  use LoopyardWeb, :controller

  alias Loopyard.{Links, People, Person}

  # No link signs in a browser at the relay's address: it cannot check this
  # server's key. It is sent to the page that says to use the app.
  plug :app_only when action in [:show, :you, :redeem]

  defp app_only(conn, _opts) do
    if LoopyardWeb.Remote.browser?(conn),
      do: conn |> redirect(to: ~p"/welcome") |> halt(),
      else: conn
  end

  # Getting in is a few short steps, each a page: first that you have
  # arrived and where (after a browser's warning that is the thing to say),
  # then who you are. Neither uses the link up.
  #
  # The arrived page only explains a browser's certificate warning, so it is
  # shown over the network alone; on the machine itself, and for one more
  # device of someone already here, the page is the sign-in itself.
  def show(conn, %{"code" => code}) do
    case Links.peek(code) do
      # A link that only asks (Add a device): it lets nobody in. Its device
      # goes to the sign-in page, which shows a code and waits for the
      # person who made the link to allow it there.
      {:ok, %{"kind" => "ask"}} ->
        case People.authenticate(get_session(conn, "device")) do
          # Already signed in on this browser: nothing to allow. The page
          # that showed the code is told who it is, and this one goes home.
          {person, _device} ->
            {name, _kind} = People.describe(user_agent(conn))
            Loopyard.broadcast(topic(code), {:link, :already, name, person.name})
            redirect(conn, to: ~p"/")

          nil ->
            tell(code, :opened, conn)
            redirect(conn, to: ~p"/welcome?#{[ask: code]}")
        end

      # The app, started at a page its connect link named, which has run
      # out since: the sign-in page asks for it all the same.
      :error ->
        if LoopyardWeb.Shell.app?(conn),
          do: redirect(conn, to: ~p"/welcome"),
          else: page_for(conn, code)

      _ ->
        page_for(conn, code)
    end
  end

  defp page_for(conn, code) do
    device? = match?({:ok, %{"kind" => "device"}}, Links.peek(code))
    # Whoever made the link hears that it has been opened ("Launch the app").
    if device?, do: tell(code, :opened, conn)
    page(conn, code, if(conn.scheme == :https and not device?, do: :arrived, else: :you), nil)
  end

  def you(conn, %{"code" => code}), do: page(conn, code, :you, nil)

  def redeem(conn, %{"code" => code} = params) do
    case Links.peek(code) do
      {:ok, %{"kind" => kind}} when kind in ["owner", "person"] ->
        role = if kind == "owner", do: "owner", else: "member"

        # The name is looked at before the link is spent, so a name already
        # taken does not cost the person their invitation.
        with :ok <- People.name_free(params["name"]),
             {:ok, _link} <- Links.redeem(code),
             {:ok, person} <- People.create(params["name"], role) do
          # The first owner's setup carries on to their Claude account,
          # unless this Loopyard has one already (it was in use before
          # anyone signed in this way).
          new? = kind == "owner" and Loopyard.Accounts.list() == []
          sign_in(conn, person, if(new?, do: ~p"/accounts/new", else: ~p"/"))
        else
          {:error, text} -> page(conn, code, :you, text)
          :error -> page(conn, code, :you, nil)
        end

      {:ok, %{"kind" => "device", "person_id" => person_id}} ->
        with %Person{} = person <- People.get(person_id),
             {:ok, _link} <- Links.redeem(code) do
          # Said to whoever made the link ("Launch the app" waits for it).
          tell(code, :signed_in, conn)
          # The page the link was made on, when it says one; else the page
          # this device was after when it was sent to sign in.
          to = Enum.find([params["to"], get_session(conn, "back")], &local?/1)
          sign_in(conn, person, to || ~p"/")
        else
          _ -> page(conn, code, :you, nil)
        end

      _ ->
        page(conn, code, :you, nil)
    end
  end

  @doc "Connecting the app is one of the ways of adding a device now."
  def moved(conn, _params), do: redirect(conn, to: ~p"/people/devices/new")

  @doc "Sign this device out: its secret stops working and it is taken off the person's list."
  def signout(conn, _params) do
    People.remove_device(conn.assigns.device.id)

    conn
    |> configure_session(drop: true)
    |> redirect(to: ~p"/welcome")
  end

  defp sign_in(conn, person, to) do
    {_device, secret} = People.add_device(person, user_agent(conn), LoopyardWeb.Remote.from(conn))

    conn
    |> configure_session(renew: true)
    |> clear_session()
    |> put_session("device", secret)
    |> redirect(to: to)
  end

  defp local?("/" <> _ = path),
    do: not String.starts_with?(path, "//") and not String.contains?(path, ["\\", "\n", "\r"])
  defp local?(_), do: false

  @doc """
  The topic an asking link's progress is told on: the page that made it
  (`LoopyardWeb.AddDeviceLive`) hears when it is opened, and then which
  waiting code its device shows (`LoopyardWeb.WelcomeLive`).
  """
  def topic(code), do: "link:" <> code

  defp tell(code, what, conn) do
    {name, _kind} = People.describe(user_agent(conn))
    Loopyard.broadcast(topic(code), {:link, what, name})
  end

  defp page(conn, code, step, error) do
    {device_name, _kind} = People.describe(user_agent(conn))

    assigns =
      case Links.peek(code) do
        {:ok, %{"kind" => "owner"}} ->
          [what: :owner]

        {:ok, %{"kind" => "person"}} ->
          [what: :person]

        {:ok, %{"kind" => "device", "person_id" => person_id}} ->
          case People.get(person_id) do
            nil ->
              [what: :spent]

            person ->
              [what: :device, person: person]
          end

        _ ->
          [what: :spent]
      end

    conn
    |> put_status(if assigns[:what] == :spent, do: :gone, else: :ok)
    |> render(
      :show,
      [
        code: code,
        step: step,
        error: error,
        host: conn.host <> if(conn.port in [80, 443], do: "", else: ":#{conn.port}"),
        name: conn.params["name"] || "",
        server: Loopyard.Machines.local().name,
        device_name: device_name,
        to: if(local?(conn.params["to"]), do: conn.params["to"]),
        set_up?: People.any?(),
        # Over the network this page was reached through the browser's
        # warning about the server's own certificate: said so, with the end
        # of the key, so the person knows where they have arrived.
        secure?: conn.scheme == :https,
        key_tail: LoopyardWeb.JoinHTML.key_tail(),
        address: conn.remote_ip |> :inet.ntoa() |> to_string(),
        page_title: "Loopyard"
      ] ++ assigns
    )
  end

  defp user_agent(conn), do: conn |> get_req_header("user-agent") |> List.first()
end
