#!/bin/bash
set -euxo pipefail
# Install k3s (lightweight Kubernetes).
# Traefik is disabled: we use NodePorts and want to save RAM on a 2 GB server.
curl -sfL https://get.k3s.io | INSTALL_K3S_EXEC="server --disable traefik --write-kubeconfig-mode 644" sh -