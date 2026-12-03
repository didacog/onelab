SHELL := /bin/bash
.DEFAULT_GOAL := help
.NOTPARALLEL:
.PHONY: help deps check plan vault deploy destroy status ui keys backup-state gpu-install gpu-status gpu-vfio gpu-native

help:
	@printf '%s\n' \
	  'make deps         Install controller dependencies (macOS / supported Linux)' \
	  'make check        Read-only configuration / connectivity checks' \
	  'make plan         Preview Terraform changes without applying' \
	  'make vault        Create local encrypted OneDeploy credentials (if absent)' \
	  'make deploy       Provision infrastructure and deploy OpenNebula' \
	  'make destroy      Delete lab VMs, disks and networks; retain base image/pool' \
	  'make keys         Refresh trusted guest SSH keys without redeploying' \
	  'make status       Show lab resource state and OpenNebula status' \
	  'make ui           Open a local SSH tunnel to Sunstone (Ctrl-C to close)' \
	  'make backup-state Save a private local Terraform state snapshot' \
	  'make gpu-install  Install/update the GPU utility on VMHOST' \
	  'make gpu-status   Show physical GPU ownership' \
	  'make gpu-vfio     Prepare configured GPU for passthrough' \
	  'make gpu-native   Restore native GPU ownership (VMs stopped)'

deps:
	@bash scripts/deps.sh

check plan vault deploy destroy status ui keys backup-state gpu-install gpu-status gpu-vfio gpu-native:
	@bash scripts/onelab.sh $@
