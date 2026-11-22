#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
IMAGE=${PIR_STAGING_IMAGE:-still-pir-staging-service:local}
STATE=${1:-"$(mktemp -d /tmp/still-pir-staging-XXXXXX)"}
STATE=$(realpath "$STATE")
DATASET="$STATE/dataset"; mkdir -p "$DATASET"; chmod 755 "$STATE" "$DATASET"
ROWS=${PIR_STAGING_ROWS:-10000}
python3 - "$DATASET" "$ROWS" <<'PY'
from pathlib import Path
import json,sys
out=Path(sys.argv[1]); rows=int(sys.argv[2]); shards=1
while rows + 1 > shards * 50000: shards *= 2
with (out/'input.txtpb').open('w') as f:
    f.write('rows { keyword: "staging.example.test" value: "1" }\n')
    for i in range(rows): f.write(f'rows {{ keyword: "generated-{i:06d}.staging.test/path" value: "1" }}\n')
(out/'url-config.json').write_text(json.dumps({'inputDatabase':'input.txtpb','outputDatabase':'url-SHARD_ID.bin','outputPirParameters':'url-SHARD_ID.params.txtpb','rlweParameters':'n_4096_logq_27_28_28_logt_5','sharding':{'shardCount':shards},'trialsPerShard':2,'databaseType':'keyword'},indent=2)+'\n')
PY
docker run --rm --name "still-pir-staging-dataset-$$" --cpus=4 --user "$(id -u):$(id -g)" -v "$DATASET:/dataset" -w /dataset --entrypoint /usr/local/bin/PIRProcessDatabase "$IMAGE" /dataset/url-config.json >/dev/null
python3 - "$STATE" <<'PYCODE'
import json, pathlib, secrets, sys
state=pathlib.Path(sys.argv[1]); token=secrets.token_urlsafe(24)
shards=json.loads((state/'dataset/url-config.json').read_text())['sharding']['shardCount']
config={'tokens':[token], 'issuerRequestUri':'https://127.0.0.1:18080/issue', 'usecases':[{'fileStem':'/srv/dataset/url','shardCount':shards,'name':'dev.openbrick.still.phone-protection.url.filtering'}]}
(state/'service-config.json').write_text(json.dumps(config))
(state/'user-token.txt').write_text(token)
(state/'user-token.txt').chmod(0o600)
PYCODE
chmod 644 "$STATE/service-config.json"
printf '%s\n' "$STATE"
