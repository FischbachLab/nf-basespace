#!/usr/bin/env bash
# Download the FASTQ datasets of a BaseSpace project, skipping QcFailed datasets.
#
# Usage: bs_download_datasets.sh <api_server> <access_token> <project_name> <outdir>
#
# A requeued run leaves the old FASTQ datasets in the project marked QcFailed;
# `bs download project` fetches both copies, so every lane would be merged twice.
#
# Writes <outdir>/datasets.tsv (Id<TAB>Name, one line per downloaded dataset) and
# downloads each dataset into <outdir>/<Name>_<Id>/, the layout `bs download project` uses.
#
# Exit codes: 1 = command/download failure (worth retrying),
#             3 = unexpected data or bs output (retrying will not help).
set -euo pipefail

s=${1} # api server
t=${2} # access token
p=${3} # project name
outdir=${4}

mkdir -p "${outdir}"

bs list dataset --api-server="${s}" --access-token="${t}" --project-name="${p}" \
    -F Id -F Name -F QcStatus -f csv > "${outdir}/datasets.csv" \
    || { echo "ERROR: bs list dataset failed for project ${p}" >&2; exit 1; }

# Stop if the expected columns are missing; otherwise the QcFailed filter would
# silently match nothing and the duplicated lanes would come back.
awk -F, 'NR==1 {
             sub(/\r$/, "")
             for (c=1; c<=NF; c++) col[$c]=c
             if (!col["Id"] || !col["Name"] || !col["QcStatus"]) {
                 print "ERROR: bs list dataset output lacks Id/Name/QcStatus columns: " $0 > "/dev/stderr"
                 exit 3
             }
             next
         }
         { sub(/\r$/, "") }
         $col["QcStatus"] == "QcFailed" { print "skipping QcFailed dataset: " $col["Name"] " (" $col["Id"] ")" > "/dev/stderr"; next }
         { print $col["Id"] "\t" $col["Name"] }' "${outdir}/datasets.csv" > "${outdir}/datasets.tsv"

n=$(wc -l < "${outdir}/datasets.tsv")
if [ "$n" -eq 0 ]; then
    echo "ERROR: no usable datasets in project ${p}" >&2
    exit 3
fi

echo "Downloading ${n} datasets"
while IFS=$'\t' read -r id name; do
    bs download dataset --api-server="${s}" --access-token="${t}" -i "${id}" \
        -o "${outdir}/${name}_${id}" --extension fastq.gz \
        || { echo "ERROR: download failed for ${name} (${id})" >&2; exit 1; }
done < "${outdir}/datasets.tsv"
