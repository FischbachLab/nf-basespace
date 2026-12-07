#!/usr/bin/env nextflow
nextflow.enable.dsl=2

/*
 * Transfer FASTQ files from Illumina BaseSpace to AWS S3.
 */

params.help = false

def usage = """
Usage:
  nextflow run nf-basespace --seqtype <MiSeq|NextSeq> --project <BaseSpace project name> [--output <s3 path>]

Options:
  --seqtype   MiSeq or NextSeq (case-insensitive; default: ${params.seqtype})
  --project   project name as shown in BaseSpace (required)
  --output    base output path (default: ${params.output});
              files go to <output>/<MiSeq|NextSeq>/<project>/
  --container container with the BaseSpace CLI (default: ${params.container})
"""

if (params.help) {
    log.info usage
    exit 0
}

if (!params.project) {
    log.error "--project is required\n${usage}"
    exit 1
}

def seqtype = params.seqtype.toString().toLowerCase()
if (!(seqtype in ['miseq', 'nextseq'])) {
    log.error "Unknown --seqtype '${params.seqtype}': use MiSeq or NextSeq"
    exit 1
}
def seq = (seqtype == 'miseq') ? 'MiSeq' : 'NextSeq'

log.info """
project                   : ${params.project}
seqtype                   : ${seq}
output                    : ${params.output}/${seq}/${params.project}/
"""

/*
 * Download the FASTQ files from BaseSpace (MiSeq: as is, under fastqs/;
 * NextSeq: lanes merged into one R1/R2 per sample) and publish them to S3.
 *
 * The BaseSpace server and token are read from AWS Secrets Manager inside the task
 * and kept in shell variables, so they are never written to the work directory
 * (.command.sh, .command.out), which stays on S3 when a run fails.
 */
process transfer_seq_files {
    cpus 2
    memory 8.GB

    container params.container

    publishDir "${params.output}/${seq}/${params.project}/", mode: 'copy', overwrite: true

    output:
    path(seq == 'MiSeq' ? 'fastqs/*.fastq.gz' : '*.fastq.gz')

    script:
    def processScript = (seq == 'MiSeq') ? 'process_miseq.sh' : 'process_nextseq.sh'
    def outDir        = (seq == 'MiSeq') ? 'fastqs' : '.'
    """
    s=\$(get_basespace_secret.sh BASESPACE_API_SERVER)
    t=\$(get_basespace_secret.sh BASESPACE_API_TOKEN)
    ${processScript} "\$s" "\$t" "${params.project}" "${params.output}"
    mkdir -p ${outDir}
    mv tmp_*/fastqs/*.fastq.gz ${outDir}/
    """
}

workflow {
    transfer_seq_files()
}
