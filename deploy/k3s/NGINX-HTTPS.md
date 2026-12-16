# NiFi HTTPS reverse proxy on EC2

This setup places Nginx on the Ubuntu EC2 host in front of the NiFi K3s
NodePort. Nginx serves a publicly trusted Let's Encrypt certificate on TCP
443 and proxies to NiFi's existing HTTPS listener on
`https://127.0.0.1:30443`.

## Prerequisites

- `nifi.mountaingoat.in` has an A record pointing to this EC2 instance's
  current public IPv4 address.
- The EC2 security group and subnet network ACL allow inbound TCP 80 and 443.
- NiFi is healthy and its NodePort responds locally on
  `https://127.0.0.1:30443/nifi/`.
- TCP 22 remains restricted to trusted administrator IPs.

## Install

From the repository root on the EC2 host:

```bash
git pull
sudo CERTBOT_EMAIL=admin@example.com bash deploy/k3s/install-nifi-nginx-proxy.sh
```

Replace the example email with an address you monitor. If omitted, Certbot
registers without an email address.

The installer is intended to be rerun safely. It installs Nginx and Certbot,
uses the webroot HTTP-01 challenge, requests or reuses the certificate,
writes one Nginx site, validates the configuration, and reloads Nginx.
Certbot's systemd timer handles renewal; a deploy hook reloads Nginx after
successful renewal.

## Deployment order

1. Merge the accompanying manifest change so the main NiFi container has
   `NIFI_WEB_PROXY_HOST=nifi.mountaingoat.in` (port 443 is the HTTPS default).
2. Run the existing **Deploy NiFi to K3s** workflow with the currently deployed
   immutable image tag. This applies the manifest and restarts NiFi.
3. Add inbound TCP 80 and 443 to the EC2 security group. Restrict TCP 22 to
   trusted administrator IPs.
4. Run the installer above on the EC2 host.
5. Verify `https://nifi.mountaingoat.in/nifi/` from a browser.

## Security follow-up

After confirming the reverse proxy works, remove the public inbound security
group rule for TCP 30443. Nginx reaches that NodePort over EC2 loopback, so
public clients should use only TCP 443 (and TCP 80 for ACME validation and
HTTP-to-HTTPS redirection). Do not remove SSH access or change the NiFi PVC.

The NiFi-to-Nginx upstream remains HTTPS but uses the deployment's self-signed
certificate. Nginx disables certificate verification for this loopback-only
upstream. Browser-facing TLS is independently provided by Let's Encrypt.
