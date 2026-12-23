CREATE TABLE account (
    account_id uuid PRIMARY KEY,
    email_lookup bytea NOT NULL UNIQUE,
    password_hash text NOT NULL,
    home_region text NOT NULL,
    country char(2) NOT NULL,
    active boolean NOT NULL DEFAULT true,
    explicit_filter boolean NOT NULL DEFAULT false,
    plan text NOT NULL DEFAULT 'free' CHECK (plan IN ('free', 'premium')),
    tier text NOT NULL DEFAULT 'free'
        CHECK (tier IN ('free', 'individual', 'duo', 'family', 'student')),
    plan_version timestamptz NOT NULL DEFAULT '-infinity',
    premium_until timestamptz
);

CREATE TABLE applied_payment (
    event_id uuid PRIMARY KEY,
    account_id uuid NOT NULL REFERENCES account(account_id),
    request_hash bytea NOT NULL,
    received_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE release (
    release_id uuid PRIMARY KEY,
    supplier_id uuid NOT NULL,
    status text NOT NULL CHECK (status IN
        ('awaitingUpload','processing','awaitingModeration','approved','published','rejected','withdrawn')),
    release_at timestamptz NOT NULL,
    countries char(2)[] NOT NULL,
    uses_ai boolean NOT NULL,
    version bigint NOT NULL CHECK (version > 0),
    metadata jsonb NOT NULL,
    audio_keys text[] NOT NULL DEFAULT '{}',
    media_ready_at timestamptz,
    prewarmed_at timestamptz,
    published_at timestamptz,
    updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX release_supplier_idx ON release(supplier_id, updated_at DESC);
CREATE INDEX release_due_idx ON release(release_at)
    WHERE status = 'approved' AND media_ready_at IS NOT NULL;
CREATE INDEX release_published_country_idx ON release USING gin(countries);

CREATE TABLE track_policy (
    track_id uuid PRIMARY KEY,
    release_id uuid NOT NULL REFERENCES release(release_id),
    artist_id uuid NOT NULL,
    explicit boolean NOT NULL,
    assets jsonb NOT NULL,
    fingerprint bytea,
    version bigint NOT NULL
);
CREATE INDEX track_policy_release_idx ON track_policy(release_id);
CREATE INDEX track_policy_fingerprint_idx ON track_policy(fingerprint);

CREATE TABLE idempotency_result (
    actor_id uuid NOT NULL,
    operation text NOT NULL,
    request_key uuid NOT NULL,
    request_hash bytea NOT NULL,
    result jsonb NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (actor_id, operation, request_key)
);

CREATE TABLE supplier_quota (
    supplier_id uuid NOT NULL,
    day date NOT NULL,
    tracks integer NOT NULL CHECK (tracks >= 0),
    PRIMARY KEY (supplier_id, day)
);

CREATE TABLE release_outbox (
    event_id uuid PRIMARY KEY,
    release_id uuid NOT NULL REFERENCES release(release_id),
    version bigint NOT NULL,
    topic text NOT NULL CHECK (topic IN ('release-changes', 'release-publications')),
    payload jsonb NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    sent_at timestamptz,
    UNIQUE (release_id, version, topic)
);
CREATE INDEX release_outbox_pending_idx ON release_outbox(topic, created_at, event_id)
    WHERE sent_at IS NULL;

CREATE TABLE rights_change (
    country char(2) NOT NULL,
    seq bigint GENERATED ALWAYS AS IDENTITY,
    track_id uuid NOT NULL REFERENCES track_policy(track_id),
    revoked boolean NOT NULL,
    changed_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (country, seq)
);
CREATE INDEX rights_change_time_idx ON rights_change(changed_at);

CREATE TABLE playlist (
    playlist_id uuid PRIMARY KEY,
    owner_id uuid NOT NULL REFERENCES account(account_id),
    public_id uuid NOT NULL UNIQUE DEFAULT gen_random_uuid(),
    title text NOT NULL,
    visibility text NOT NULL CHECK (visibility IN ('public','private')),
    version bigint NOT NULL DEFAULT 1,
    deleted_at timestamptz,
    updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX playlist_owner_idx ON playlist(owner_id, updated_at DESC);
CREATE TABLE playlist_search_projection (
    public_id uuid PRIMARY KEY,
    version bigint NOT NULL,
    title text,
    visible boolean NOT NULL,
    updated_at timestamptz NOT NULL DEFAULT now(),
    CHECK (visible OR title IS NULL)
);
CREATE INDEX playlist_search_projection_poll_idx
    ON playlist_search_projection(updated_at, public_id);
CREATE TABLE playlist_access (
    playlist_id uuid NOT NULL REFERENCES playlist(playlist_id),
    collaborator_id uuid NOT NULL,
    PRIMARY KEY (playlist_id, collaborator_id)
);
CREATE TABLE playlist_item (
    playlist_id uuid NOT NULL REFERENCES playlist(playlist_id),
    track_id uuid NOT NULL,
    position bigint NOT NULL,
    PRIMARY KEY (playlist_id, track_id),
    UNIQUE (playlist_id, position) DEFERRABLE INITIALLY DEFERRED
);

CREATE TABLE library_item (
    account_id uuid NOT NULL REFERENCES account(account_id),
    kind text NOT NULL CHECK (kind IN ('track','album','artist','playlist')),
    item_id uuid NOT NULL,
    relation text NOT NULL CHECK (relation IN ('saved','followed','presaved')),
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (account_id, relation, kind, item_id)
);
CREATE INDEX library_targets_idx ON library_item(relation, kind, item_id, account_id);
CREATE INDEX library_listing_idx ON library_item(account_id, relation, created_at DESC, item_id DESC);

CREATE TABLE handled_publication (
    event_id uuid PRIMARY KEY,
    release_id uuid NOT NULL,
    publication_version bigint NOT NULL,
    processed_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (release_id, publication_version)
);
CREATE TABLE registered_push_device (
    account_id uuid NOT NULL REFERENCES account(account_id),
    device_id uuid NOT NULL,
    device_token text NOT NULL,
    language text NOT NULL,
    PRIMARY KEY (account_id, device_id)
);
CREATE TABLE notification_outbox (
    notification_id uuid PRIMARY KEY,
    event_id uuid NOT NULL REFERENCES handled_publication(event_id),
    account_id uuid NOT NULL REFERENCES account(account_id),
    device_id uuid NOT NULL,
    payload jsonb NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    sent_at timestamptz,
    failure_status integer,
    UNIQUE (event_id, account_id, device_id)
);
CREATE INDEX notification_pending_idx ON notification_outbox(created_at, notification_id)
    WHERE sent_at IS NULL AND failure_status IS NULL;

CREATE TABLE royalty_run (
    settlement_month date PRIMARY KEY,
    report_id uuid NOT NULL UNIQUE,
    tracks_total integer NOT NULL,
    report_hash bytea NOT NULL,
    completed_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE royalty_ledger (
    settlement_month date NOT NULL REFERENCES royalty_run(settlement_month),
    track_id uuid NOT NULL,
    country char(2) NOT NULL,
    plan text NOT NULL CHECK (plan IN ('free','premium')),
    plays bigint NOT NULL CHECK (plays > 0),
    amount_minor bigint NOT NULL CHECK (amount_minor >= 0),
    currency char(3) NOT NULL,
    PRIMARY KEY (settlement_month, track_id, country, plan, currency)
);

-- authenticateAccount (33, С1)
PREPARE authenticateAccount(bytea) AS
SELECT account_id, password_hash, active, home_region, country
FROM account WHERE email_lookup = $1;

-- readPlaybackPolicy (4a, С1)
PREPARE readPlaybackPolicy(uuid, uuid) AS
SELECT a.account_id, a.active, a.country, a.explicit_filter,
       CASE WHEN a.premium_until > statement_timestamp() THEN a.plan ELSE 'free' END AS plan,
       a.premium_until, t.track_id, t.explicit, t.assets,
       r.status, r.version, r.release_at, r.countries,
       (r.status IN ('approved','published') AND r.media_ready_at IS NOT NULL AND r.release_at <= statement_timestamp()
        AND a.country = ANY(r.countries)) AS available
FROM account a CROSS JOIN track_policy t JOIN release r USING (release_id)
WHERE a.account_id = $1 AND t.track_id = $2;

-- applyPaymentRecord (4b, С1)
PREPARE applyPaymentRecord(uuid, uuid, bytea, text, text, timestamptz, timestamptz) AS
WITH added AS (
    INSERT INTO applied_payment(event_id, account_id, request_hash)
    VALUES ($1, $2, $3) ON CONFLICT (event_id) DO NOTHING
    RETURNING account_id
)
UPDATE account a SET plan = $4, tier = $5, plan_version = $6, premium_until = $7
FROM added WHERE a.account_id = added.account_id AND a.plan_version < $6
RETURNING a.account_id, a.plan_version;
PREPARE readPaymentHash(uuid) AS
SELECT request_hash FROM applied_payment WHERE event_id = $1;

-- readUserLibrary (11a, С3)
PREPARE readPlaylist(uuid, uuid, char(2), bigint, int) AS
SELECT p.title, p.visibility, p.version, i.track_id, i.position,
       coalesce(r.status IN ('approved','published') AND r.media_ready_at IS NOT NULL AND r.release_at <= statement_timestamp() AND $3 = ANY(r.countries), false) AS available
FROM playlist p
LEFT JOIN playlist_item i ON p.playlist_id = i.playlist_id AND i.position > $4
LEFT JOIN track_policy t ON t.track_id = i.track_id
LEFT JOIN release r ON r.release_id = t.release_id
WHERE (p.playlist_id = $1 OR p.public_id = $1) AND p.deleted_at IS NULL
  AND (p.owner_id = $2 OR p.visibility = 'public'
       OR EXISTS (SELECT 1 FROM playlist_access pa
                  WHERE pa.playlist_id = $1 AND pa.collaborator_id = $2))
ORDER BY i.position LIMIT $5;
PREPARE readSavedItems(uuid, text, timestamptz, uuid, int) AS
SELECT li.kind, li.item_id, li.created_at,
       CASE WHEN li.kind = 'track'
            THEN coalesce(r.status IN ('approved','published') AND r.media_ready_at IS NOT NULL AND r.release_at <= statement_timestamp() AND a.country = ANY(r.countries), false)
            ELSE true END AS available
FROM library_item li
JOIN account a USING (account_id)
LEFT JOIN track_policy t ON li.kind = 'track' AND t.track_id = li.item_id
LEFT JOIN release r ON r.release_id = t.release_id
WHERE li.account_id = $1 AND li.relation = $2 AND (li.created_at, li.item_id) < ($3, $4)
ORDER BY li.created_at DESC, li.item_id DESC LIMIT $5;

-- writeUserLibrary (11b, С3)
PREPARE lockOperation(uuid, text, uuid) AS
SELECT pg_advisory_xact_lock(hashtextextended($1::text || ':' || $2 || ':' || $3::text, 0));
PREPARE getOperationResult(uuid, text, uuid) AS
SELECT request_hash, result FROM idempotency_result
WHERE actor_id = $1 AND operation = $2 AND request_key = $3;
PREPARE saveOperationResult(uuid, text, uuid, bytea, jsonb) AS
INSERT INTO idempotency_result(actor_id, operation, request_key, request_hash, result)
VALUES ($1, $2, $3, $4, $5);

PREPARE lockPlaylist(uuid) AS
SELECT playlist_id, owner_id, visibility, version, deleted_at
FROM playlist WHERE playlist_id = $1 FOR UPDATE;
PREPARE createPlaylist(uuid, uuid, text, text) AS
INSERT INTO playlist(playlist_id, owner_id, title, visibility) VALUES ($1,$2,$3,$4)
RETURNING playlist_id, version, updated_at;
PREPARE updatePlaylist(uuid, text, text, timestamptz) AS
UPDATE playlist SET title = $2, visibility = $3, deleted_at = $4,
                    version = version + 1, updated_at = now()
WHERE playlist_id = $1
  AND (deleted_at IS NULL OR deleted_at > now() - interval '90 days')
RETURNING playlist_id, version, updated_at;
PREPARE addPlaylistTrack(uuid, uuid) AS
INSERT INTO playlist_item(playlist_id, track_id, position)
SELECT $1, $2, coalesce(max(position), 0) + 1 FROM playlist_item
WHERE playlist_id = $1 HAVING count(*) < 10000
ON CONFLICT (playlist_id, track_id) DO NOTHING;
PREPARE removePlaylistTrack(uuid, uuid) AS
DELETE FROM playlist_item WHERE playlist_id = $1 AND track_id = $2;

PREPARE shiftPlaylistPositions(uuid, uuid, bigint, bigint, bigint) AS
UPDATE playlist_item SET position = position + $5
WHERE playlist_id = $1 AND track_id <> $2 AND position BETWEEN $3 AND $4;
PREPARE movePlaylistTrack(uuid, uuid, bigint) AS
UPDATE playlist_item SET position = $3 WHERE playlist_id = $1 AND track_id = $2;
PREPARE addCollaborator(uuid, uuid) AS
INSERT INTO playlist_access VALUES ($1,$2) ON CONFLICT DO NOTHING;
PREPARE removeCollaborator(uuid, uuid) AS
DELETE FROM playlist_access WHERE playlist_id = $1 AND collaborator_id = $2;
PREPARE setLibraryItem(uuid, text, uuid, text) AS
INSERT INTO library_item(account_id, kind, item_id, relation) VALUES ($1,$2,$3,$4)
ON CONFLICT DO NOTHING;
PREPARE removeLibraryItem(uuid, text, uuid, text) AS
DELETE FROM library_item WHERE account_id = $1 AND kind = $2 AND item_id = $3 AND relation = $4;

PREPARE enqueuePlaylistProjection(uuid) AS
INSERT INTO playlist_search_projection(public_id, version, title, visible)
SELECT public_id, version,
       CASE WHEN visibility = 'public' AND deleted_at IS NULL THEN title END,
       visibility = 'public' AND deleted_at IS NULL
FROM playlist WHERE playlist_id = $1
ON CONFLICT (public_id) DO UPDATE
SET version = EXCLUDED.version, title = EXCLUDED.title,
    visible = EXCLUDED.visible, updated_at = statement_timestamp()
WHERE playlist_search_projection.version < EXCLUDED.version;
-- pollDueReleases (26b, С3)
PREPARE pollPlaylistProjections(timestamptz, uuid, int) AS
SELECT public_id, version, title, visible, updated_at
FROM playlist_search_projection WHERE (updated_at, public_id) > ($1,$2)
ORDER BY updated_at, public_id LIMIT $3;

-- applyReleaseToLibrary (11c, С3/С5)
PREPARE applyReleaseToLibrary(uuid, uuid, bigint, uuid, uuid[], jsonb) AS
WITH accepted AS (
    INSERT INTO handled_publication(event_id, release_id, publication_version)
    VALUES ($1, $2, $3) ON CONFLICT DO NOTHING RETURNING event_id
), presaves AS (
    DELETE FROM library_item
    WHERE relation = 'presaved' AND kind = 'album' AND item_id = $4
      AND EXISTS (SELECT 1 FROM accepted)
    RETURNING account_id
), saved AS (
    INSERT INTO library_item(account_id, kind, item_id, relation)
    SELECT account_id, 'album', $4, 'saved' FROM presaves
    ON CONFLICT DO NOTHING
)
INSERT INTO notification_outbox(notification_id, event_id, account_id, device_id, payload)
SELECT gen_random_uuid(), $1, d.account_id, d.device_id, $6
FROM registered_push_device d
JOIN (
    SELECT account_id FROM presaves
    UNION
    SELECT account_id FROM library_item
    WHERE relation = 'followed' AND kind = 'artist' AND item_id = ANY($5)
) u USING (account_id)
WHERE EXISTS (SELECT 1 FROM accepted)
ON CONFLICT (event_id, account_id, device_id) DO NOTHING;

-- readNotificationOutbox (11d, С3/С5)
-- markNotificationSent (11e, С3/С5)
PREPARE readNotificationOutbox(int) AS
SELECT o.notification_id, o.payload, d.device_token, d.language
FROM notification_outbox o JOIN registered_push_device d USING (account_id, device_id)
WHERE o.sent_at IS NULL AND o.failure_status IS NULL
ORDER BY o.created_at, o.notification_id LIMIT $1;
PREPARE markNotificationSent(uuid, int) AS
UPDATE notification_outbox
SET sent_at = CASE WHEN $2 IS NULL THEN now() END, failure_status = $2
WHERE notification_id = $1 AND sent_at IS NULL AND failure_status IS NULL;

-- writeReleaseState (20a, С5)
PREPARE reserveSupplierQuota(uuid, date, int, int) AS
INSERT INTO supplier_quota(supplier_id, day, tracks)
SELECT $1, $2, $3 WHERE $3 <= $4
ON CONFLICT (supplier_id, day) DO UPDATE SET tracks = supplier_quota.tracks + EXCLUDED.tracks
WHERE supplier_quota.tracks + EXCLUDED.tracks <= $4
RETURNING tracks;
PREPARE createReleaseRecord(uuid, uuid, timestamptz, char(2)[], boolean, jsonb) AS
INSERT INTO release(release_id, supplier_id, release_at, countries, uses_ai, metadata, status, version)
VALUES ($1, $2, $3, $4, $5, $6, 'awaitingUpload', 1);
PREPARE readReleaseRecord(uuid) AS
SELECT supplier_id, status, countries, release_at, metadata, version
FROM release WHERE release_id = $1 FOR UPDATE;
PREPARE changeReleaseRecord(uuid, bigint, text, char(2)[]) AS
UPDATE release SET status = $3, countries = coalesce($4, countries),
                   version = version + 1, updated_at = now()
WHERE release_id = $1 AND version = $2
RETURNING version, status, countries;
PREPARE addRightsChange(char(2), uuid, boolean) AS
INSERT INTO rights_change(country, track_id, revoked) VALUES ($1,$2,$3);
PREPARE addReleaseOutbox(uuid, uuid, bigint, text, jsonb) AS
INSERT INTO release_outbox(event_id, release_id, version, topic, payload)
VALUES ($1, $2, $3, $4, $5) ON CONFLICT (release_id, version, topic) DO NOTHING;

-- pollReleaseOutbox (20b, С5)
-- markReleaseEventSent (20c, С5)
PREPARE pollReleaseOutbox(int) AS
SELECT event_id, release_id, version, payload FROM release_outbox
WHERE topic = 'release-changes' AND sent_at IS NULL
ORDER BY created_at, event_id LIMIT $1;
PREPARE markReleaseEventSent(uuid) AS
UPDATE release_outbox SET sent_at = now()
WHERE event_id = $1 AND topic = 'release-changes' AND sent_at IS NULL;

-- updateMediaState (26a, С5)
PREPARE updateMediaState(uuid, bigint, text, text[], timestamptz, timestamptz) AS
UPDATE release SET status = $3, audio_keys = coalesce($4, audio_keys),
                   media_ready_at = coalesce($5, media_ready_at),
                   prewarmed_at = coalesce($6, prewarmed_at), updated_at = now(),
                   version = version + CASE WHEN status <> $3 THEN 1 ELSE 0 END,
                   published_at = CASE WHEN $3 = 'published' THEN coalesce(published_at, now())
                                       ELSE published_at END
WHERE release_id = $1 AND version = $2
  AND ($3 <> 'published' OR (status IN ('approved','published') AND release_at <= now()))
RETURNING release_id, version, status;
PREPARE writeTrackPolicy(uuid, uuid, uuid, boolean, jsonb, bytea, bigint) AS
INSERT INTO track_policy(track_id, release_id, artist_id, explicit, assets, fingerprint, version)
VALUES ($1,$2,$3,$4,$5,$6,$7)
ON CONFLICT (track_id) DO UPDATE
SET assets = EXCLUDED.assets, fingerprint = EXCLUDED.fingerprint, version = EXCLUDED.version
WHERE track_policy.version < EXCLUDED.version;
PREPARE findMediaFingerprint(bytea) AS
SELECT track_id, release_id FROM track_policy WHERE fingerprint = $1;
-- pollDueReleases (26b, С1/С5)
PREPARE pollDueReleases(interval, int) AS
SELECT release_id, version, release_at, audio_keys, prewarmed_at, metadata, countries
FROM release
WHERE status = 'approved' AND media_ready_at IS NOT NULL
  AND release_at <= now() + $1 AND (release_at <= now() OR prewarmed_at IS NULL)
ORDER BY release_at LIMIT $2;
-- pollDueReleases (26b, С1)
PREPARE readRightsDeltas(char(2), bigint, int) AS
SELECT seq, track_id, revoked, changed_at FROM rights_change
WHERE country = $1 AND seq > $2 ORDER BY seq LIMIT $3;

-- pollPublicationOutbox (26c, С5)
-- markPublicationEventSent (26d, С5)
PREPARE pollPublicationOutbox(int) AS
SELECT event_id, release_id, version, payload FROM release_outbox
WHERE topic = 'release-publications' AND sent_at IS NULL
ORDER BY created_at, event_id LIMIT $1;
PREPARE markPublicationEventSent(uuid) AS
UPDATE release_outbox SET sent_at = now()
WHERE event_id = $1 AND topic = 'release-publications' AND sent_at IS NULL;

-- recordRoyaltyRun (18a, С4)

PREPARE recordRoyaltyRun(date, uuid, int, bytea) AS
INSERT INTO royalty_run(settlement_month, report_id, tracks_total, report_hash)
VALUES ($1,$2,$3,$4) ON CONFLICT (settlement_month) DO NOTHING
RETURNING report_id;
PREPARE readRoyaltyRun(date) AS
SELECT report_id, report_hash FROM royalty_run WHERE settlement_month = $1;
PREPARE insertRoyaltyLedger(date, jsonb) AS
INSERT INTO royalty_ledger(settlement_month, track_id, country, plan, plays, amount_minor, currency)
SELECT $1, track_id, country, plan, plays, amount_minor, currency
FROM jsonb_to_recordset($2) AS rows(
    track_id uuid, country char(2), plan text, plays bigint, amount_minor bigint, currency char(3)
);

-- writePublicTrackCounts (18b, С4)
CREATE TABLE public_track_count (
    track_id uuid PRIMARY KEY,
    snapshot_day date NOT NULL,
    plays bigint NOT NULL CHECK (plays >= 0),
    updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX public_track_count_poll_idx ON public_track_count(updated_at, track_id);

PREPARE writePublicTrackCounts(date, jsonb) AS
INSERT INTO public_track_count(track_id, snapshot_day, plays)
SELECT t.track_id, $1, t.plays
FROM jsonb_to_recordset($2) AS t(track_id uuid, plays bigint)
ON CONFLICT (track_id) DO UPDATE
SET snapshot_day = EXCLUDED.snapshot_day, plays = EXCLUDED.plays, updated_at = statement_timestamp()
WHERE public_track_count.snapshot_day < EXCLUDED.snapshot_day;

-- pollDueReleases (26b, С4)
PREPARE pollPublicTrackCounts(timestamptz, uuid) AS
SELECT track_id, snapshot_day, plays FROM public_track_count
WHERE (updated_at, track_id) > ($1, $2)
ORDER BY updated_at, track_id LIMIT 1000;
