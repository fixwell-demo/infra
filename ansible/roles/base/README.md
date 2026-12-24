# base

Hardens an Ubuntu 24.04 server: an admin user with key-only login and passwordless
sudo, sshd settings, ufw, fail2ban, unattended security upgrades, sysctl and UTC.

`base_admin_authorized_keys` (a list of public keys) is required. It defaults to
the key in the controller's `TF_VAR_ssh_public_key`; set it in the inventory or
with `-e` to use others. The role stops before changing anything while it is empty,
and removes keys that are not listed.

SSH is limited to `base_ssh_allow_users`: the admin user, and here the deploy user
(`group_vars/all.yml`). The role removes the sshd settings of the first boot, which
would otherwise take precedence over its own. The server's first boot (cloud-init) already
creates that user and disables root login, so connect as that user. The role
refuses to run when `ansible_user` is neither it nor `root`; `make inventory`
sets `ansible_user` and `fixwell_admin_user` to the same name.

**The Molecule test does not prove any sysctl setting** (`base_sysctl_enabled` is
off there). On the first real run, check the default interface:

```sh
sysctl net.ipv4.conf.<iface>.send_redirects   # 0
sysctl net.ipv6.conf.<iface>.accept_redirects # 0
```

**ufw does not filter ports published by Docker.** Docker writes its own firewall
rules, ahead of ufw's. The cloud firewall in front of the server is the outer
layer, and a container port that must stay private has to be published on
`127.0.0.1`.
