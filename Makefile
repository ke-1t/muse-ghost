.PHONY: test ui extended prepare $(parts)
prepare:
	bash Tools/prepare.sh
# Each part stands alone, so they run side by side.
parts := Flight/AudioQueue Flight/policy Flight/Session Flight/Screens Flight/receipts Flight/Startup Flight/WireGuard
test:
	@$(MAKE) --no-print-directory -j7 $(parts)
$(parts):
	@bash Tests/$@.sh
ui:
	bash Tests/Flight/run.sh
extended:
	bash Tests/Flight/Assets.sh
	bash Tests/Flight/Applications.sh
	bash Tests/Flight/NativeImage.sh
	bash Tests/Flight/NativeReach.sh
