defmodule LoopyardRunner.Acp.Codex.Images do
  @moduledoc "Pictures Codex looks at (`view_image`) and makes."
  use LoopyardRunner.Acp.Steps
  alias LoopyardRunner.Acp.{Image, Tools}

  # The resource link and location must agree with the native image tool.
  # Ordinary reads, failed calls and third-party resource links stay text.
  @impl true
  def result(
        id,
        %{
          raw: %{
            "name" => "view_image",
            "kind" => "read",
            "rawInput" => %{"path" => path},
            "locations" => [%{"path" => path}],
            "content" => [
              %{"type" => "content", "content" => %{"type" => "resource_link", "uri" => path}}
            ]
          }
        },
        "completed"
      )
      when is_binary(path) and path != "",
      do: {:view_image, id, path, nil}

  # Never guess a file from incomplete metadata or report silent success.
  def result(id, %{raw: %{"name" => "view_image"}}, "completed"),
    do: {:loopyard, Tools.image_result(id, "Image preview unavailable.")}

  def result(
        id,
        %{raw: %{"kind" => "other", "title" => "Image generation"} = raw} = tool,
        "completed"
      ),
      do: {:loopyard, Tools.image_result(id, Image.generated(raw, Tools.output(tool)))}

  def result(_, _, _), do: :pass
end
