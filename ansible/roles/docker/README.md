# docker

Installs Docker Engine with the Buildx and Compose plugins from Docker's apt
repository, sets log rotation and safe daemon defaults, creates the `edge` network
and `/opt/fixwell`.

The admin user is deliberately **not** in the `docker` group, which is equivalent
to root. Deployments run Docker through `sudo`.
