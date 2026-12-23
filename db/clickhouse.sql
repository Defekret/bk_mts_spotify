CREATE TABLE listening_event
(
    event_id UUID,
    playback_id UUID,
    track_id UUID,
    artist_id UUID,
    country FixedString(2),
    plan Enum8('free' = 1, 'premium' = 2),
    kind Enum8('start' = 1, 'end' = 2),
    played_ms UInt32,
    occurred_at DateTime64(3, 'UTC'),
    accepted_at DateTime64(3, 'UTC'),
    validation_version UInt64
)
ENGINE = ReplicatedReplacingMergeTree(
    '/clickhouse/{installation}/{shard}/listening_event', '{replica}', validation_version
)
PARTITION BY toYYYYMM(occurred_at)
ORDER BY (playback_id, event_id)
TTL toDateTime(accepted_at) + INTERVAL 13 MONTH;

CREATE TABLE listening_fact
(
    playback_id UUID,
    track_id UUID,
    artist_id UUID,
    country FixedString(2),
    plan Enum8('free' = 1, 'premium' = 2),
    started_at DateTime64(3, 'UTC'),
    ended_at DateTime64(3, 'UTC'),
    played_ms UInt32,
    decision Enum8('eligible' = 1, 'short' = 2, 'fraud' = 3, 'invalid' = 4),
    validation_version UInt64,
    processed_at DateTime64(3, 'UTC')
)
ENGINE = ReplicatedReplacingMergeTree(
    '/clickhouse/{installation}/{shard}/listening_fact', '{replica}', validation_version
)
PARTITION BY toYYYYMM(ended_at)
ORDER BY (artist_id, toDate(ended_at), track_id, playback_id)
TTL toDateTime(ended_at) + INTERVAL 13 MONTH;

-- writeListeningEvents (15a, С4)
INSERT INTO listening_event SETTINGS insert_quorum = 2
SELECT * FROM format(JSONEachRow, 'event_id UUID, playback_id UUID, track_id UUID, artist_id UUID, country FixedString(2), plan Enum8(''free'' = 1, ''premium'' = 2), kind Enum8(''start'' = 1, ''end'' = 2), played_ms UInt32, occurred_at DateTime64(3, ''UTC''), accepted_at DateTime64(3, ''UTC''), validation_version UInt64', {batch:String});
-- readEventsForPlayback (15d, С4)
SELECT event_id, playback_id, track_id, artist_id, country, plan, kind, played_ms, occurred_at
FROM listening_event FINAL
WHERE playback_id IN {playbackIds:Array(UUID)}
  AND occurred_at >= {minEventTime:DateTime64(3)}
  AND occurred_at < {maxEventTime:DateTime64(3)};
-- writeListeningFacts (15e, С4)
INSERT INTO listening_fact SETTINGS insert_quorum = 2
SELECT * FROM format(JSONEachRow, 'playback_id UUID, track_id UUID, artist_id UUID, country FixedString(2), plan Enum8(''free'' = 1, ''premium'' = 2), started_at DateTime64(3, ''UTC''), ended_at DateTime64(3, ''UTC''), played_ms UInt32, decision Enum8(''eligible'' = 1, ''short'' = 2, ''fraud'' = 3, ''invalid'' = 4), validation_version UInt64, processed_at DateTime64(3, ''UTC'')', {batch:String});

-- queryArtistStats (17, С4)
SELECT track_id, country, toDate(ended_at) AS day, uniqExact(playback_id) AS plays
FROM listening_fact FINAL
WHERE artist_id = {artistId:UUID}
  AND ended_at >= {fromTime:DateTime64(3)}
  AND ended_at < {toTime:DateTime64(3)}
  AND (NOT {filterTrack:Bool} OR track_id = {trackId:UUID})
  AND (NOT {filterCountry:Bool} OR country = {country:FixedString(2)})
  AND (NOT {hasCursor:Bool}
       OR (track_id, country, toDate(ended_at)) >
          ({cursorTrack:UUID}, {cursorCountry:FixedString(2)}, {cursorDay:Date}))
  AND decision = 'eligible' AND played_ms >= 30000
GROUP BY track_id, country, day
ORDER BY track_id, country, day
LIMIT {limit:UInt32};

-- readRoyaltyAggregates (15b, С4)
SELECT track_id, country, plan, uniqExact(playback_id) AS plays
FROM listening_fact FINAL
WHERE ended_at >= {monthStart:DateTime64(3)} AND ended_at < {monthEnd:DateTime64(3)}
  AND decision = 'eligible' AND played_ms >= 30000
  AND (NOT {hasCursor:Bool} OR (track_id, country, toString(plan)) >
       ({cursorTrack:UUID}, {cursorCountry:FixedString(2)}, {cursorPlan:String}))
GROUP BY track_id, country, plan
ORDER BY track_id, country, plan
LIMIT 1000;

SELECT track_id, uniqExact(playback_id) AS annual_plays
FROM listening_fact FINAL
WHERE ended_at >= {yearStart:DateTime64(3)} AND ended_at < {monthEnd:DateTime64(3)}
  AND decision = 'eligible' AND played_ms >= 30000
  AND (NOT {hasCursor:Bool} OR track_id > {cursorTrack:UUID})
GROUP BY track_id
ORDER BY track_id
LIMIT 1000;

-- readPublicTrackCounts (15c, С4)
SELECT track_id, uniqCombined64(playback_id) AS plays
FROM listening_fact FINAL
WHERE ended_at >= {fromTime:DateTime64(3)}
  AND ended_at < {toTime:DateTime64(3)}
  AND track_id > {cursorTrack:UUID}
  AND decision = 'eligible' AND played_ms >= 30000
GROUP BY track_id
ORDER BY track_id
LIMIT 1000;
