#!/usr/bin/env bash
# Startup-window check: while a campaign is running, start a fresh container and
# docker-stop it 0.05-0.2 s later, nine times. Each stop must exit cleanly without
# skipping or re-sending, then a last container finishes and duplicates are counted.
# Usage: startup-window.sh <image> <puid|default> <subscribers>
set -u
IMG=$1; MODE=$2; N=$3
NET=lmtest-net; PG=lmtest-pg; MP=lmtest-mailpit; APP=lmtest-app
docker network create $NET >/dev/null 2>&1
docker rm -f $PG $MP $APP >/dev/null 2>&1
docker run -d --name $PG --network $NET -e POSTGRES_USER=listmonk -e POSTGRES_PASSWORD=listmonk -e POSTGRES_DB=listmonk postgres:17-alpine >/dev/null
docker run -d --name $MP --network $NET -e MP_MAX_MESSAGES=0 -p 127.0.0.1:18025:8025 axllent/mailpit:latest >/dev/null
for i in $(seq 1 40); do docker exec $PG pg_isready -U listmonk >/dev/null 2>&1 && break; sleep 1; done
sleep 2
P(){ docker exec -i $PG psql -q -t -A -U listmonk listmonk; }
ENV=(-e LISTMONK_app__address=0.0.0.0:9000 -e LISTMONK_db__host=$PG -e LISTMONK_db__port=5432
     -e LISTMONK_db__user=listmonk -e LISTMONK_db__password=listmonk -e LISTMONK_db__database=listmonk
     -e LISTMONK_db__ssl_mode=disable -e LISTMONK_ADMIN_USER=admin -e LISTMONK_ADMIN_PASSWORD=adminpass123)
[ "$MODE" != default ] && ENV+=(-e PUID=$MODE -e PGID=$MODE)
docker run --rm --network $NET "${ENV[@]}" $IMG ./listmonk --install --yes --config '' >/dev/null 2>&1 || { echo "install failed"; exit 1; }
P <<SQL
UPDATE settings SET value='[{"enabled":true,"exclude_from_default":false,"host":"$MP","port":1025,"auth_protocol":"none","username":"","password":"","hello_hostname":"","max_conns":4,"idle_timeout":"15s","wait_timeout":"5s","max_msg_retries":1,"msg_retry_delay":"10ms","tls_type":"none","tls_skip_verify":true,"email_headers":[],"from_addresses":[]}]' WHERE key='smtp';
UPDATE settings SET value='[]' WHERE key='app.notify_emails';
UPDATE settings SET value='4' WHERE key='app.concurrency';
UPDATE settings SET value='100' WHERE key='app.message_rate';
UPDATE settings SET value='200' WHERE key='app.batch_size';
DELETE FROM subscriber_lists; DELETE FROM subscribers; DELETE FROM campaign_lists; DELETE FROM campaigns;
INSERT INTO subscribers (uuid,email,name) SELECT gen_random_uuid(), 'u'||g||'@test.local', 'U'||g FROM generate_series(1,$N) g;
INSERT INTO subscriber_lists (subscriber_id,list_id,status) SELECT id,1,'confirmed' FROM subscribers;
INSERT INTO campaigns (uuid,name,subject,from_email,body,content_type,messenger,status,template_id)
  VALUES (gen_random_uuid(),'test','Hi','App <app@test.local>','Hello','plain','email','running',(SELECT id FROM templates WHERE is_default LIMIT 1));
INSERT INTO campaign_lists (campaign_id,list_id,list_name) SELECT id,1,'l' FROM campaigns;
SQL
mp_total(){ curl -s "http://127.0.0.1:18025/api/v1/messages?limit=1" | python3 -c 'import json,sys;print(json.load(sys.stdin)["messages_count"])' 2>/dev/null || echo 0; }
mp_dump(){ python3 - <<'PY'
import json,urllib.request
emails=[];start=0
while True:
    d=json.load(urllib.request.urlopen(f"http://127.0.0.1:18025/api/v1/messages?start={start}&limit=1000"))
    m=d.get("messages",[])
    if not m: break
    for x in m: emails+= [t["Address"] for t in x["To"]]
    start+=len(m)
open("/tmp/lmtest-received.txt","w").write("\n".join(emails)+"\n")
PY
}
check(){
  mp_dump; docker cp /tmp/lmtest-received.txt $PG:/tmp/r.txt >/dev/null
  P <<'SQL'
CREATE TEMP TABLE r(email TEXT); \copy r FROM '/tmp/r.txt'
WITH c AS (SELECT sent, last_subscriber_id cp, status FROM campaigns),
     got AS (SELECT DISTINCT s.id FROM subscribers s JOIN r USING(email))
SELECT 'db sent=' || c.sent || ' last_sub=' || c.cp
 || ' | mailpit=' || (SELECT COUNT(*) FROM r WHERE email<>'')
 || ' | would SKIP=' || (SELECT COUNT(*) FROM subscribers s WHERE s.id<=c.cp AND s.id NOT IN (SELECT id FROM got))
 || ' would RE-SEND=' || (SELECT COUNT(*) FROM got WHERE id>c.cp) FROM c;
SQL
}
# Startup window: start a container while a campaign is 'running', docker stop it after D seconds.
echo "STARTWIN image=$IMG user=$MODE subscribers=$N"
for d in 0.05 0.1 0.2 0.05 0.1 0.2 0.05 0.1 0.2; do
  docker run -d --name $APP --network $NET "${ENV[@]}" $IMG >/dev/null
  sleep $d
  t0=$(date +%s.%N); docker stop $APP >/dev/null; t1=$(date +%s.%N)
  printf "stop at %ss: exit=%s took=%.1fs | " $d "$(docker inspect -f '{{.State.ExitCode}}' $APP)" "$(echo "$t1-$t0" | bc)"
  check
  docker rm $APP >/dev/null
done
docker run -d --name $APP --network $NET "${ENV[@]}" $IMG >/dev/null
t=0; until [ "$(echo 'SELECT status FROM campaigns' | P)" = finished ] || [ $t -ge 900 ]; do sleep 0.2; t=$((t+1)); done
sleep 1; docker stop $APP >/dev/null; docker rm $APP >/dev/null
mp_dump
all=$(grep -c . /tmp/lmtest-received.txt); uniq=$(sort -u /tmp/lmtest-received.txt | grep -c .)
echo "FINAL: received=$all unique=$uniq of $N | duplicates=$((all-uniq)) | missing=$((N-uniq))"
docker rm -f $PG $MP >/dev/null
