#!/usr/bin/env bash
# Download FASTQs for a BaseSpace MiSeq project into one directory (files are not merged).
#
# Usage: process_miseq.sh <api_server> <access_token> <project_name> <output_path (unused)>
#
# Exit codes: 1 = command/download failure (worth retrying),
#             3 = data validation failure (retrying will not help).
# No `set -x`: it would print the access token into the task log.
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

# 2. Move every FASTQ into ${FASTQS}. QcFailed datasets were skipped, so a file name
#    should appear only once; an identical copy is ignored, a different one is an error
#    (the old script kept whichever copy was larger, which is a guess).
conflicts=0
unmatched=0
declare -A has_fastq=()
while IFS=$'\t' read -r id name; do
    files=("${MYTMP}/${name}_${id}"/*.fastq.gz)
    [ ${#files[@]} -gt 0 ] || continue
    # Dataset names are <sample> or, with one dataset per lane, <sample>_L00N.
    base=${name%_L[0-9][0-9][0-9]}
    has_fastq[$name]=1
    has_fastq[$base]=1

    if ! grep -qxF -e "$name" -e "$base" "${MYTMP}/sample_list.txt"; then
        echo "ERROR: dataset ${name} (${id}) has FASTQs but matches no biosample" >&2
        unmatched=$((unmatched + 1))
    fi

    for f in "${files[@]}"; do
        dest="${FASTQS}/$(basename "$f")"
        if [ -e "$dest" ]; then
            if cmp -s "$f" "$dest"; then
                echo "Skipping identical duplicate: $f"
            else
                echo "ERROR: $(basename "$f") exists in more than one dataset with different content: $f" >&2
                conflicts=$((conflicts + 1))
            fi
        else
            mv "$f" "$dest"
        fi
    done
done < "$DATASETS"

# 3. Every biosample must have at least one FASTQ.
missing=()
while read -r i; do
    [ -n "$i" ] || continue
    [ -n "${has_fastq[$i]:-}" ] || missing+=("$i")
done < "${MYTMP}/sample_list.txt"

n=$(find "${FASTQS}" -maxdepth 1 -name '*.fastq.gz' | wc -l)
echo "Collected ${n} FASTQ files"
if [ "$n" -eq 0 ] || [ ${#missing[@]} -gt 0 ] || [ "$conflicts" -gt 0 ] || [ "$unmatched" -gt 0 ]; then
    [ ${#missing[@]} -eq 0 ] || echo "ERROR: ${#missing[@]} sample(s) without FASTQs: ${missing[*]}" >&2
    exit 3
fi
