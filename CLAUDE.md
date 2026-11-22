# Notes for Claude Code

## Cloud cost estimates include inter-region transfer
Every cost estimate for a cloud run (before submitting, in docs, in job records) includes
inter-region data transfer, not only compute. Transfer = every GB between the job's VMs and the
region holding the bucket and image registry, times the provider's inter-region rate (Google
Cloud: about $0.02/GiB between North American regions, more between continents, nothing within
one region). Count outputs written, inputs read, image pulls, and intermediate files that are
copied and later deleted, such as restart files copied after every segment: those can cost more
than the compute itself.
