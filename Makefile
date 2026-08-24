SHELL := /bin/bash
CLUSTER ?= k8s-memory-lab
CONTEXT ?= kind-$(CLUSTER)
NS ?= k8s-memory-lab
IMAGE ?= memory-lab:dev

.PHONY: setup prerequisites build test validate verify-safe cluster namespace load-image status cleanup \
        exp1 exp2 exp3 exp4 exp5 exp6 exp7 exp8 exp9 \
        clean-exp1 clean-exp2 clean-exp3 clean-exp4 clean-exp5 clean-exp6 clean-exp7 clean-exp8

setup:
	./scripts/setup.sh

prerequisites:
	./scripts/prerequisites.sh

build:
	docker build -t $(IMAGE) apps/memory-lab

test:
	mkdir -p .cache/go-build
	cd apps/memory-lab && GOCACHE='$(CURDIR)/.cache/go-build' go test -race ./... && GOCACHE='$(CURDIR)/.cache/go-build' go vet ./...

validate:
	./scripts/validate.sh

verify-safe:
	./scripts/verify-safe.sh

cluster: prerequisites
	@if ! kind get clusters | grep -Fxq '$(CLUSTER)'; then kind create cluster --name '$(CLUSTER)' --config kind/cluster.yaml --wait 120s; fi

namespace: cluster
	kubectl --context '$(CONTEXT)' apply -f manifests/namespace.yaml

load-image: build cluster
	kind load docker-image '$(IMAGE)' --name '$(CLUSTER)'

exp1: load-image namespace clean-exp1
	kubectl --context '$(CONTEXT)' apply -f manifests/01-request-vs-limit

exp2: load-image namespace clean-exp2
	kubectl --context '$(CONTEXT)' apply -f manifests/02-anonymous-memory

exp3: load-image namespace clean-exp3
	kubectl --context '$(CONTEXT)' apply -f manifests/03-page-cache

exp4: load-image namespace clean-exp4
	kubectl --context '$(CONTEXT)' apply -f manifests/04-reclaim

exp5: load-image namespace clean-exp5
	kubectl --context '$(CONTEXT)' apply -f manifests/05-memory-events

exp6: load-image namespace clean-exp6
	kubectl --context '$(CONTEXT)' apply -f manifests/06-oom-kill

exp7: load-image namespace clean-exp7
	kubectl --context '$(CONTEXT)' apply -f manifests/07-multiple-processes

exp8: load-image namespace clean-exp8
	kubectl --context '$(CONTEXT)' apply -f manifests/08-qos

exp9:
	@printf 'Manual/disruptive experiment. Read docs/experiments.md, then run ./scripts/create-pressure-cluster.sh\n'

clean-exp1 clean-exp2 clean-exp3 clean-exp4 clean-exp5 clean-exp6 clean-exp7 clean-exp8:
	@target='$@'; number="$${target#clean-exp}"; kubectl --context '$(CONTEXT)' -n '$(NS)' delete all -l "lab.k8s.io/experiment=$$(printf '%02d' "$$number")" --ignore-not-found --wait=true

status:
	./scripts/status.sh

cleanup:
	./scripts/cleanup.sh
