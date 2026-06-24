# SPDX-License-Identifier: GPL-2.0
# Convenience targets. The real work lives in tests/ and scripts/.

.PHONY: test apply clean help

help:
	@echo "targets:"
	@echo "  make test     run fast local checks (syntax + logic), no kernel tree"
	@echo "  make apply    fetch virt-pvm/linux@pvm and apply the patch (into ./work)"
	@echo "  make clean    remove local build artifacts"
	@echo ""
	@echo "build/objtool verification (needs a kernel tree):"
	@echo "  ./scripts/verify-build.sh ./work/linux-pvm [--full]"

test:
	./tests/run-tests.sh

apply:
	./scripts/fetch-and-apply.sh

clean:
	rm -f tests/*.o tests/logic_test tests/syntax_test
	rm -rf work
