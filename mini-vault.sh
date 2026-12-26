#!/bin/sh
set -e
minikube start
kubectl wait --for=condition=ready pod/vault-0 -n vault --timeout=180s
./vault.sh
kubectl rollout restart deployment -n micro2
