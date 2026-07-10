IMAGE_TAG ?= sha-localtest
NAMESPACE ?= coolkit
RELEASE ?= coolkit
CHART ?= charts/coolkit
RENDERED ?= /tmp/coolkit-rendered.yaml

.PHONY: lint
lint:
	helm lint $(CHART) --set image.tag=$(IMAGE_TAG)

.PHONY: template
template:
	helm template $(RELEASE) $(CHART) --namespace $(NAMESPACE) --set image.tag=$(IMAGE_TAG)

.PHONY: render
render:
	helm template $(RELEASE) $(CHART) --namespace $(NAMESPACE) --set image.tag=$(IMAGE_TAG) > $(RENDERED)

.PHONY: dry-run
dry-run: render
	kubectl create namespace $(NAMESPACE) --dry-run=client -o yaml | kubectl apply -f -
	kubectl apply --dry-run=server --validate=true -f $(RENDERED)

.PHONY: helm-dry-run
helm-dry-run:
	helm upgrade --install $(RELEASE) $(CHART) --namespace $(NAMESPACE) --set image.tag=$(IMAGE_TAG) --dry-run=server --debug

.PHONY: check
check: lint dry-run helm-dry-run

.PHONY: install-help
install-help:
	@echo "Install command:"
	@echo "  helm upgrade --install $(RELEASE) $(CHART) \\"
	@echo "    --namespace $(NAMESPACE) \\"
	@echo "    --create-namespace \\"
	@echo "    --set image.tag=<immutable-sha-tag>"
	@echo ""
	@echo "Common options:"
	@echo "  --set database.existingSecret=<secret-name>"
	@echo "  --set serviceMonitor.enabled=true"
	@echo "  --set keda.metricsApi.valueLocation=<json-path>"
	@echo "  --set keda.metricsApi.targetValue=<target>"
	@echo ""
	@echo "Example with current Make variables:"
	@echo "  helm upgrade --install $(RELEASE) $(CHART) --namespace $(NAMESPACE) --create-namespace --set image.tag=$(IMAGE_TAG)"
