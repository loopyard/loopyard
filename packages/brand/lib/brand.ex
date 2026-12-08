defmodule Brand do
  @moduledoc """
  The Loopyard brand mark + wordmark, per the guidelines at loopyard.ai/branding.

  The mark is the official **trefoil knot** (three interleaved loops, no beginning,
  no end) — the exact geometry served by the branding endpoint
  (`/branding/logo.svg`), embedded unmodified except that `stroke` is
  `currentColor` so it renders **dark-on-light / light-on-dark** with the theme (a
  brand "Do") rather than inverting a fixed asset (a brand "Don't"). Do not redraw,
  add fills/gradients/shadows, or rotate the static mark.

  The wordmark is always lowercase **"loopyard"** — "Loopyard"/"LOOPYARD" violates
  brand, so callers must not capitalize it.
  """
  use Phoenix.Component

  # The trefoil path, viewBox "-3.5 -3.5 7 7", stroke-width 0.4 — straight from
  # the branding endpoint (color=currentColor substituted at render).
  @mark_path "M 0.000 -0.866 L 0.131 -0.825 L 0.261 -0.780 L 0.391 -0.731 L 0.520 -0.678 L 0.648 -0.623 L 0.774 -0.565 L 0.899 -0.504 L 1.021 -0.441 L 1.141 -0.376 L 1.259 -0.310 L 1.373 -0.242 L 1.485 -0.173 L 1.592 -0.103 L 1.697 -0.033 L 1.797 0.037 L 1.893 0.108 L 1.985 0.178 L 2.072 0.247 L 2.154 0.316 L 2.232 0.384 L 2.305 0.451 L 2.372 0.516 L 2.434 0.579 L 2.490 0.641 L 2.541 0.701 L 2.586 0.758 L 2.625 0.814 L 2.658 0.867 L 2.686 0.918 L 2.707 0.966 L 2.723 1.012 L 2.732 1.054 L 2.736 1.095 L 2.733 1.132 L 2.725 1.167 L 2.711 1.199 L 2.691 1.228 L 2.666 1.254 L 2.635 1.278 L 2.598 1.299 L 2.556 1.317 L 2.509 1.333 L 2.457 1.346 L 2.400 1.357 L 2.338 1.365 L 2.272 1.371 L 2.201 1.374 L 2.127 1.375 L 2.048 1.374 L 1.966 1.371 L 1.880 1.365 L 1.792 1.358 L 1.700 1.349 L 1.606 1.337 L 1.509 1.324 L 1.410 1.309 L 1.310 1.292 L 1.208 1.274 L 1.104 1.254 L 1.000 1.232 L 0.895 1.209 L 0.790 1.183 L 0.684 1.157 L 0.579 1.128 L 0.474 1.098 L 0.370 1.066 L 0.267 1.033 L 0.165 0.998 L 0.064 0.961 L -0.034 0.922 L -0.130 0.882 L -0.225 0.840 L -0.316 0.796 L -0.405 0.750 L -0.490 0.702 L -0.573 0.652 L -0.652 0.600 L -0.727 0.547 L -0.799 0.491 L -0.866 0.433 L -0.929 0.373 L -0.988 0.311 L -1.043 0.247 L -1.093 0.181 L -1.138 0.112 L -1.179 0.042 L -1.215 -0.030 L -1.246 -0.105 L -1.272 -0.181 L -1.293 -0.259 L -1.309 -0.339 L -1.320 -0.420 L -1.326 -0.503 L -1.327 -0.588 L -1.323 -0.673 L -1.314 -0.760 L -1.301 -0.848 L -1.282 -0.937 L -1.260 -1.026 L -1.232 -1.116 L -1.200 -1.206 L -1.164 -1.296 L -1.124 -1.385 L -1.080 -1.475 L -1.032 -1.563 L -0.980 -1.650 L -0.925 -1.736 L -0.867 -1.820 L -0.805 -1.903 L -0.741 -1.983 L -0.675 -2.061 L -0.606 -2.136 L -0.535 -2.207 L -0.462 -2.276 L -0.387 -2.340 L -0.311 -2.401 L -0.234 -2.457 L -0.157 -2.509 L -0.078 -2.556 L -0.000 -2.598 L 0.078 -2.635 L 0.157 -2.666 L 0.234 -2.691 L 0.311 -2.710 L 0.387 -2.723 L 0.462 -2.730 L 0.535 -2.730 L 0.606 -2.723 L 0.675 -2.710 L 0.741 -2.690 L 0.805 -2.663 L 0.867 -2.629 L 0.925 -2.589 L 0.980 -2.541 L 1.032 -2.487 L 1.080 -2.426 L 1.124 -2.358 L 1.164 -2.284 L 1.200 -2.203 L 1.232 -2.116 L 1.260 -2.023 L 1.282 -1.925 L 1.301 -1.821 L 1.314 -1.711 L 1.323 -1.597 L 1.327 -1.479 L 1.326 -1.356 L 1.320 -1.229 L 1.309 -1.099 L 1.293 -0.966 L 1.272 -0.830 L 1.246 -0.692 L 1.215 -0.553 L 1.179 -0.412 L 1.138 -0.270 L 1.093 -0.128 L 1.043 0.013 L 0.988 0.155 L 0.929 0.295 L 0.866 0.433 L 0.799 0.569 L 0.727 0.703 L 0.652 0.834 L 0.573 0.961 L 0.490 1.085 L 0.405 1.204 L 0.316 1.318 L 0.225 1.428 L 0.130 1.531 L 0.034 1.629 L -0.064 1.721 L -0.165 1.807 L -0.267 1.886 L -0.370 1.957 L -0.474 2.022 L -0.579 2.079 L -0.684 2.129 L -0.790 2.171 L -0.895 2.205 L -1.000 2.232 L -1.104 2.251 L -1.208 2.262 L -1.310 2.265 L -1.410 2.260 L -1.509 2.248 L -1.606 2.228 L -1.700 2.201 L -1.792 2.167 L -1.880 2.126 L -1.966 2.078 L -2.048 2.023 L -2.127 1.963 L -2.201 1.896 L -2.272 1.825 L -2.338 1.748 L -2.400 1.666 L -2.457 1.580 L -2.509 1.489 L -2.556 1.396 L -2.598 1.299 L -2.635 1.200 L -2.666 1.098 L -2.691 0.995 L -2.711 0.890 L -2.725 0.784 L -2.733 0.678 L -2.736 0.572 L -2.732 0.467 L -2.723 0.362 L -2.707 0.259 L -2.686 0.157 L -2.658 0.058 L -2.625 -0.039 L -2.586 -0.133 L -2.541 -0.223 L -2.490 -0.310 L -2.434 -0.393 L -2.372 -0.472 L -2.305 -0.546 L -2.232 -0.616 L -2.154 -0.681 L -2.072 -0.740 L -1.985 -0.795 L -1.893 -0.843 L -1.797 -0.887 L -1.697 -0.924 L -1.592 -0.956 L -1.485 -0.982 L -1.373 -1.002 L -1.259 -1.017 L -1.141 -1.026 L -1.021 -1.029 L -0.899 -1.027 L -0.774 -1.019 L -0.648 -1.006 L -0.520 -0.987 L -0.391 -0.964 L -0.261 -0.936 L -0.131 -0.903 L -0.000 -0.866 Z"

  @doc """
  The trefoil mark. `class` sizes it (default 1.5rem square). Inherits color.

  `animated` renders the THINKING variant: the knot turns slowly and breathes
  (see `.loop-thinking` in brand.css), on a box around the svg so only the
  compositor moves it. This is the sanctioned exception to "do not rotate the
  mark": motion here MEANS "working".
  """
  attr :class, :string, default: "w-6 h-6"
  attr :animated, :boolean, default: false

  def mark(%{animated: true} = assigns) do
    assigns = assign(assigns, :d, @mark_path)

    # Thinking, the knot turns and breathes on a plain box around the svg:
    # the phone's compositor moves a box without the page doing anything a
    # frame. Animated on the svg (and its dash), every frame of every
    # thinking mark was restyled and repainted for as long as an agent
    # worked, and a phone stayed busy and warm.
    ~H"""
    <span class={["loop-thinking", @class]} role="img" aria-label="Loopyard">
      <svg
        viewBox="-3.5 -3.5 7 7"
        fill="none"
        stroke="currentColor"
        stroke-width="0.4"
        stroke-linecap="round"
        stroke-linejoin="round"
        class="block h-full w-full"
        aria-hidden="true"
      >
        <path d={@d} />
      </svg>
    </span>
    """
  end

  def mark(assigns) do
    assigns = assign(assigns, :d, @mark_path)

    ~H"""
    <svg
      viewBox="-3.5 -3.5 7 7"
      fill="none"
      stroke="currentColor"
      stroke-width="0.4"
      stroke-linecap="round"
      stroke-linejoin="round"
      class={@class}
      role="img"
      aria-label="Loopyard"
    >
      <path d={@d} />
    </svg>
    """
  end

  @doc """
  Mark + lowercase wordmark, as a unit. `wordmark_class` styles the text; omit the
  mark with `mark={false}` when only the word is wanted.
  """
  attr :mark, :boolean, default: true
  attr :mark_class, :string, default: "w-6 h-6 flex-none"
  attr :wordmark_class, :string, default: "font-semibold tracking-tight"

  def logo(assigns) do
    ~H"""
    <span class="inline-flex items-center gap-2 min-w-0">
      <.mark :if={@mark} class={@mark_class} />
      <span class={["lowercase", @wordmark_class]}>loopyard</span>
    </span>
    """
  end
end
