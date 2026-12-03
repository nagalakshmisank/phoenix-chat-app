defmodule Przma.Vault.FileSharing do
  @moduledoc """
  Sharing a file from my vault, three ways:

    1. To the Commons      shareFileToCommons(fileId)
                           the file appears in my files/public space, so
                           every PRZMA user sees it in commonsFiles. No
                           re-upload: same bytes (CAS), one more reference.
    2. To a circle         shareFileToCircle(fileId, circleId, caption)
                           posted as a circle message with the file
                           attached; members download it with
                           messageBlobUrl (same as any attachment).
    3. By share link       createFileShareLink(fileId, audience, …)
                           -> {PRZMA_APP_URL}/share/{token}
                           Opens ONLY for signed-in PRZMA users, and only
                           for the link's audience:
                             przma_users   any signed-in PRZMA user
                             circle        active members of one circle (audienceRef = circle id)
                             user          one person (audienceRef = their DID)
                           The owner can always open their own links.

  Share links (table przma_share.file_links):
    * the token is random (24 bytes); only its SHA-256 is stored;
    * expiry 1 hour .. 30 days (default 7 days); optional download limit;
    * the owner lists and revokes their links;
    * each download URL handed out is counted and audited
      (file.share_link.used); the URL itself lives 5 minutes;
    * the link opens exactly ONE file: the backend checks the file still
      exists in the owner's space with the same content before every
      download, and never exposes anything else in the vault.

  Files in the "personal" space can never be shared.
  """

  alias Przma.AppLinks
  alias Przma.Authz.{Db, Telemetry}
  alias Przma.Circle.Members
  alias Przma.Social.Directory
  alias Przma.Vault.Files

  @default_hours 168
  @max_hours 720
  @max_downloads 10_000
  @shareable_spaces ["private", "public"]
  @audiences ["przma_users", "circle", "user"]

  # ── 1. Commons ───────────────────────────────────────────────────────

  def to_commons(%{did: did, gid: gid}, file_id) do
    actor = actor(did)

    with {:ok, file} <- Files.get_file(actor, gid, did, file_id, "private") do
      Files.copy_to_space(actor, gid, file, "public")
    end
  end

  # ── 2. Circle ────────────────────────────────────────────────────────

  def to_circle(%{did: did, gid: gid} = me, file_id, circle_id, caption \\ nil, space \\ "private") do
    with :ok <- check(space in @shareable_spaces, :space_not_shareable),
         {:ok, file} <- Files.get_file(actor(did), gid, did, file_id, space) do
      Przma.Circle.Messages.send(me, circle_id, %{
        content: caption,
        object_cas: file["content_cas"],
        object_name: file["name"],
        object_mime: file["mime_type"]
      })
    end
  end

  # ── 3. Share links ───────────────────────────────────────────────────

  def create_link(%{did: did, gid: gid}, file_id, opts \\ %{}) do
    space = opts[:space] || "private"
    audience = opts[:audience] || "przma_users"
    ref = opts[:audience_ref]
    hours = (opts[:expires_in_hours] || @default_hours) |> max(1) |> min(@max_hours)
    max_dl = if is_integer(opts[:max_downloads]) and opts[:max_downloads] > 0, do: min(opts[:max_downloads], @max_downloads), else: nil

    with :ok <- check(space in @shareable_spaces, :space_not_shareable),
         :ok <- check(audience in @audiences, :invalid_audience),
         :ok <- check_audience_ref(did, audience, ref),
         {:ok, file} <- Files.get_file(actor(did), gid, did, file_id, space) do
      token = new_token()
      expires_at = DateTime.utc_now() |> DateTime.add(hours * 3600, :second) |> DateTime.truncate(:second)

      sql = """
      INSERT INTO przma_share.file_links
        (token_hash, token_prefix, owner_did, file_id, file_space, content_cas, file_name, mime_type,
         size_bytes, audience, audience_ref, expires_at, max_downloads)
      VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13)
      RETURNING *
      """

      params = [
        hash(token), String.slice(token, 0, 8), did, file_id, space, file["content_cas"], file["name"],
        file["mime_type"], file["size_bytes"], audience, if(audience == "przma_users", do: nil, else: ref),
        expires_at, max_dl
      ]

      with {:ok, row} when is_map(row) <- Db.one(sql, params) do
        Telemetry.audit(%{
          actor: did,
          action: "file.share_link.created",
          target_type: "file",
          target_id: file_id,
          after: %{link_id: row.id, audience: audience, audience_ref: row.audience_ref, expires_at: expires_at}
        })

        {:ok, row |> view() |> Map.merge(%{token: token, url: AppLinks.share_url(token)})}
      end
    end
  end

  def my_links(did) do
    with {:ok, rows} <-
           Db.all("SELECT * FROM przma_share.file_links WHERE owner_did = $1 ORDER BY created_at DESC LIMIT 200", [did]) do
      {:ok, Enum.map(rows, &view/1)}
    end
  end

  def revoke_link(%{did: did}, link_id) do
    sql = """
    UPDATE przma_share.file_links SET revoked_at = now()
     WHERE id = $1 AND owner_did = $2 AND revoked_at IS NULL
    RETURNING *
    """

    case Db.one(sql, [link_id, did]) do
      {:ok, %{} = row} ->
        Telemetry.audit(%{actor: did, action: "file.share_link.revoked", target_type: "file", target_id: row.file_id, after: %{link_id: row.id}})
        {:ok, view(row)}

      {:ok, nil} ->
        {:error, :link_not_found}

      err ->
        err
    end
  end

  @doc "What a link opens (name, type, size, owner) — before downloading."
  def info(%{did: did}, token) do
    with {:ok, link} <- find(token),
         :ok <- allowed(link, did) do
      {:ok,
       %{
         file_name: link.file_name,
         mime_type: link.mime_type,
         size_bytes: link.size_bytes,
         owner_did: link.owner_did,
         owner_name: Directory.display_name(link.owner_did),
         expires_at: iso(link.expires_at),
         downloads_left: if(link.max_downloads, do: max(link.max_downloads - link.downloads, 0), else: nil)
       }}
    end
  end

  @doc "5-minute download URL for the linked file; counts one download."
  def download_url(%{did: did}, token) do
    with {:ok, link} <- find(token),
         :ok <- allowed(link, did),
         # the file must still be in the owner's space with the same content
         {:ok, %{"content_cas" => cas}} when cas == link.content_cas <-
           Files.get_file(actor(link.owner_did), "read", link.owner_did, link.file_id, link.file_space),
         :ok <- count_download(link, did),
         {:ok, url} <-
           Files.download_url(actor(link.owner_did), "read", link.owner_did, link.content_cas,
             space: link.file_space,
             expires_in: 300
           ) do
      {:ok, %{url: url, expires_in: 300}}
    else
      {:ok, %{}} -> {:error, :file_changed}
      err -> err
    end
  end

  # ── private ──────────────────────────────────────────────────────────

  defp find(token) when is_binary(token) do
    case Db.one("SELECT * FROM przma_share.file_links WHERE token_hash = $1", [hash(token)]) do
      {:ok, %{} = link} -> {:ok, link}
      {:ok, nil} -> {:error, :link_not_found}
      err -> err
    end
  end

  defp find(_), do: {:error, :link_not_found}

  # Validity first (revoked / expired / used up), then the audience.
  defp allowed(link, did) do
    now = DateTime.utc_now()

    cond do
      link.revoked_at != nil -> {:error, :link_revoked}
      DateTime.compare(link.expires_at, now) != :gt -> {:error, :link_expired}
      link.max_downloads != nil and link.downloads >= link.max_downloads -> {:error, :link_used_up}
      did == link.owner_did -> :ok
      link.audience == "przma_users" -> :ok
      link.audience == "user" and did == link.audience_ref -> :ok
      link.audience == "circle" and match?({:ok, _}, Members.context(did, link.audience_ref)) -> :ok
      true -> {:error, :not_in_link_audience}
    end
  end

  # +1 only while the link is still valid (one statement, so two people at
  # once cannot go past max_downloads).
  defp count_download(link, did) do
    sql = """
    UPDATE przma_share.file_links SET downloads = downloads + 1, last_used_at = now()
     WHERE id = $1 AND revoked_at IS NULL AND expires_at > now()
       AND (max_downloads IS NULL OR downloads < max_downloads)
    RETURNING downloads
    """

    case Db.one(sql, [link.id]) do
      {:ok, %{}} ->
        Telemetry.audit(%{actor: did, action: "file.share_link.used", target_type: "file", target_id: link.file_id, after: %{link_id: link.id}})
        :ok

      {:ok, nil} ->
        {:error, :link_used_up}

      err ->
        err
    end
  end

  defp check_audience_ref(_did, "przma_users", _ref), do: :ok

  defp check_audience_ref(did, "circle", circle_id) when is_binary(circle_id) do
    # I can only share with a circle I am an active member of
    case Members.context(did, circle_id) do
      {:ok, _} -> :ok
      _ -> {:error, :not_a_member}
    end
  end

  defp check_audience_ref(did, "user", target) when is_binary(target) do
    cond do
      target == did -> {:error, :cannot_share_with_yourself}
      match?({:ok, _}, Directory.account(target)) -> :ok
      true -> {:error, :unknown_user}
    end
  end

  defp check_audience_ref(_did, _audience, _ref), do: {:error, :audience_ref_required}

  defp view(row) do
    now = DateTime.utc_now()

    status =
      cond do
        row.revoked_at != nil -> "revoked"
        DateTime.compare(row.expires_at, now) != :gt -> "expired"
        row.max_downloads != nil and row.downloads >= row.max_downloads -> "used_up"
        true -> "active"
      end

    %{
      id: row.id,
      token_prefix: row.token_prefix,
      file_id: row.file_id,
      file_name: row.file_name,
      file_space: row.file_space,
      audience: row.audience,
      audience_ref: row.audience_ref,
      expires_at: iso(row.expires_at),
      max_downloads: row.max_downloads,
      downloads: row.downloads,
      status: status,
      created_at: iso(row.created_at)
    }
  end

  defp new_token, do: :crypto.strong_rand_bytes(24) |> Base.url_encode64(padding: false)
  defp hash(token), do: :crypto.hash(:sha256, token) |> Base.encode16(case: :lower)

  defp iso(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
  defp iso(%NaiveDateTime{} = dt), do: NaiveDateTime.to_iso8601(dt) <> "Z"
  defp iso(other), do: other

  defp actor(did), do: %{did: did, origin_instance_id: nil, portable_grant: nil}

  defp check(true, _reason), do: :ok
  defp check(false, reason), do: {:error, reason}
end
