#!/usr/bin/env bash
# Stream Open Images train-split human labels, keep only relevant classes,
# then keep train image metadata (licence, author) for images that matter.
set -euo pipefail
D="${1:-$HOME/.local/share/openbrick/still-recall/openimages}"
cd "$D"
python3 -I - <<'PY' > mids.txt
import csv
want = set("""Lingerie|Lingerie top|Brassiere|Panties|Undergarment|Underpants|Thong|Briefs|Corset|Garter|Nightwear|Bikini|Swimwear|Swimsuit top|Swimsuit bottom|One-piece swimsuit|Fetish model|Pin-up girl|Erotic dance|Lap dance|Pole dance|Go-go dancing|Neo-burlesque|Nude photography|Art model|Barechested|Bodybuilder|Bodybuilding|Trunks|Abdomen|Navel|Thigh|Crop top|Miniskirt|Stocking|Tights|Leotard|Sports bra|Bodysuit|Photo shoot|Model|Fashion model|Selfie|Beach|Bed|Kiss|Gym|Yoga|Dance|Dancer|Belly dance|Child|Toddler|Baby|Child model|Boy|Girl""".split("|"))
for r in csv.reader(open("oidv7-class-descriptions.csv", encoding="utf-8")):
    if r[1] in want:
        print(r[0])
PY
echo "mids: $(wc -l < mids.txt)"
curl -sSf https://storage.googleapis.com/openimages/v7/oidv7-train-annotations-human-imagelabels.csv \
  | awk -F, 'NR==FNR{m[$1]=1; next} FNR==1 || ($3 in m)' mids.txt - > train-annotations-human-imagelabels.filtered.csv
echo "labels: $(wc -l < train-annotations-human-imagelabels.filtered.csv)"
cut -d, -f1 train-annotations-human-imagelabels.filtered.csv | sort -u > train-ids.txt
curl -sSf https://storage.googleapis.com/openimages/v6/oidv6-train-images-with-labels-with-rotation.csv \
  | awk -F, 'NR==FNR{m[$1]=1; next} FNR==1 || ($1 in m)' train-ids.txt - > train-images-with-rotation.filtered.csv
echo "meta: $(wc -l < train-images-with-rotation.filtered.csv)"
