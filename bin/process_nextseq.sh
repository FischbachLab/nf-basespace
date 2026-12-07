#!/usr/bin/env bash
# Download FASTQs for a BaseSpace project and merge lanes into one R1/R2 per sample.
#
# Usage: process_nextseq.sh <api_server> <access_token> <project_name> <output_path (unused)>
#
# Exit codes: 1 = command/download failure (worth retrying),
#             3 = data validation failure (retrying will not help).
set -euo pipefail
shopt -s nullglob

s=${1} # api server
t=${2} # access token
p=${3} # project name
o=${4} # output path - not used

LOCAL=.

# Setup directory structure
OUTPUTDIR=${LOCAL}/tmp_$( date +"%Y%m%d_%H%M%S" )
MYTMP="${OUTPUTDIR}/mytmp"
FASTQS="${OUTPUTDIR}/fastqs"
mkdir -p "${MYTMP}" "${FASTQS}"

# 1. Download all datasets that are not QcFailed (writes ${MYTMP}/datasets.tsv).
bs_download_datasets.sh "${s}" "${t}" "${p}" "${MYTMP}"
DATASETS="${MYTMP}/datasets.tsv"

bs list biosample --api-server="${s}" --access-token="${t}" --project-name="${p}" -f csv \
    > "${MYTMP}/biosamples.csv" || { echo "ERROR: bs list biosample failed" >&2; exit 1; }
tail -n+2 "${MYTMP}/biosamples.csv" | cut -f1 -d, | tr -d '\r' > "${MYTMP}/sample_list.txt"

if [ ! -s "${MYTMP}/sample_list.txt" ]; then
    echo "ERROR: no biosamples in project ${p}" >&2
    exit 3
fi

# 2. Merge lanes per sample.
# Prints "<lane>\t<path>" for each file of one read (R1/R2), sorted by lane.
# A sample's datasets are named <sample> or, with one dataset per lane, <sample>_L00N.
# Matching the whole name keeps sample S1 from picking up the files of S10.
# Files without _L00N_ in the name get lane "nolane".
dataset_matches() { # <dataset name> <sample>
    [ "$1" == "$2" ] || [ "${1%_L[0-9][0-9][0-9]}" == "$2" ]
}

lane_files() {
    local sample=$1 read=$2 id name f lane
    while IFS=$'\t' read -r id name; do
        dataset_matches "$name" "$sample" || continue
        for f in "${MYTMP}/${name}_${id}"/*_${read}_001.fastq.gz; do
            lane=$(basename "$f" | grep -oE '_L[0-9]{3}_' | tr -d _ || true)
            printf '%s\t%s\n' "${lane:-nolane}" "$f"
        done
    done < "$DATASETS" | sort -k1,1
}

expected_lanes=""
missing=()
merged=0
while read -r i; do
    [ -n "$i" ] || continue
    r1_list=$(lane_files "$i" R1)
    r2_list=$(lane_files "$i" R2)

    if [ -z "$r1_list" ]; then
        echo "ERROR: no R1 FASTQs found for sample ${i}" >&2
        missing+=("$i")
        continue
    fi

    r1_lanes=$(cut -f1 <<< "$r1_list")
    r2_lanes=$(cut -f1 <<< "$r2_list")

    # Each lane must appear once per read.
    dups=$(uniq -d <<< "$r1_lanes"; uniq -d <<< "$r2_lanes")
    if [ -n "$dups" ]; then
        echo "ERROR: ${i} has more than one file for lane(s): $(sort -u <<< "$dups" | tr '\n' ' ')" >&2
        printf '%s\n' "$r1_list" "$r2_list" | cut -f2 | sed 's/^/  /' >&2
        exit 3
    fi

    # R1 and R2 must have the same lanes.
    if [ "$r1_lanes" != "$r2_lanes" ]; then
        echo "ERROR: ${i} R1 lanes ($(echo $r1_lanes)) differ from R2 lanes ($(echo $r2_lanes))" >&2
        exit 3
    fi

    # Samples may have different lanes; only warn so an unexpected difference
    # (e.g. a partial download) is visible in the log.
    if [ -z "$expected_lanes" ]; then
        expected_lanes=$r1_lanes
        echo "Lanes in first sample: $(echo $expected_lanes)"
    elif [ "$r1_lanes" != "$expected_lanes" ]; then
        echo "WARNING: ${i} has lanes ($(echo $r1_lanes)), first sample had ($(echo $expected_lanes))" >&2
    fi

    mapfile -t r1 < <(cut -f2 <<< "$r1_list")
    mapfile -t r2 < <(cut -f2 <<< "$r2_list")
    cat "${r1[@]}" > "${FASTQS}/${i}_R1.fastq.gz" && cat "${r2[@]}" > "${FASTQS}/${i}_R2.fastq.gz" \
        || { echo "ERROR: merge failed for ${i}" >&2; exit 1; }
    # Free the lane files once merged so peak disk is ~1x the project, not 2x.
    rm -f -- "${r1[@]}" "${r2[@]}"
    echo "Merged ${i}: ${#r1[@]} lane(s)"
    merged=$((merged + 1))
done < "${MYTMP}/sample_list.txt"

# 3. Every biosample must have been merged, and every downloaded FASTQ dataset
#    must belong to a biosample; otherwise the output is silently incomplete.
unmatched=0
while IFS=$'\t' read -r id name; do
    files=("${MYTMP}/${name}_${id}"/*.fastq.gz)
    if [ ${#files[@]} -gt 0 ] \
        && ! grep -qxF -e "$name" -e "${name%_L[0-9][0-9][0-9]}" "${MYTMP}/sample_list.txt"; then
        echo "ERROR: dataset ${name} (${id}) has FASTQs but matches no biosample" >&2
        unmatched=$((unmatched + 1))
    fi
done < "$DATASETS"

total=$(grep -c . "${MYTMP}/sample_list.txt" || true)
echo "Merged ${merged} of ${total} samples"
if [ ${#missing[@]} -gt 0 ] || [ "$unmatched" -gt 0 ]; then
    [ ${#missing[@]} -eq 0 ] || echo "ERROR: ${#missing[@]} sample(s) without FASTQs: ${missing[*]}" >&2
    exit 3
fi
