# base

Hardens an Ubuntu 24.04 server: an admin user with key-only login and passwordless
sudo, sshd settings, ufw, fail2ban, unattended security upgrades, sysctl and UTC.

`base_admin_authorized_keys` (a list of public keys) is required. The role stops
before changing anything while it is empty, and removes keys that are not listed.
Set it in the inventory or with `-e`.

The role disables root login. Run the playbook as `root` the first time and as the
admin user (`-u deploy`) from then on.

**ufw does not filter ports published by Docker.** Docker writes its own firewall
rules, ahead of ufw's. The cloud firewall in front of the server is the outer
layer, and a container port that must stay private has to be published on
`127.0.0.1`.
