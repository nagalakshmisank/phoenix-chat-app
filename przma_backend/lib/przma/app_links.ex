defmodule Przma.AppLinks do
  @moduledoc """
  Builds the links the app shares (circle invite links, file share links).

      PRZMA_APP_URL=https://app.przma.com      (env, default shown)

      join link    {PRZMA_APP_URL}/join/{code}     -> app calls circleInvitePreview(code), then joinCircle(code)
      share link   {PRZMA_APP_URL}/share/{token}   -> app calls sharedFile(token), then sharedFileDownloadUrl(token)

  A link only carries a code; opening it always needs a signed-in PRZMA
  user, and every check (expiry, uses, audience) is done by the backend.
  """

  def base, do: System.get_env("PRZMA_APP_URL", "https://app.przma.com") |> String.trim_trailing("/")

  def join_url(code), do: "#{base()}/join/#{code}"
  def share_url(token), do: "#{base()}/share/#{token}"
end
