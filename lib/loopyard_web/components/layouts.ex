defmodule LoopyardWeb.Layouts do
  @moduledoc "The one document every page is rendered into."
  use LoopyardWeb, :html

  embed_templates "layouts/*"
end
