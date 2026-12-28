.PHONY: test ui extended prepare prepare-mac $(parts)
prepare:
	bash Tools/prepare.sh
prepare-mac:
	bash Tools/prepare-mac.sh
# Each part stands alone, so they run side by side.
parts := Flight/AudioQueue Flight/policy Flight/Session Flight/Screens Flight/receipts Flight/Startup Flight/WireGuard Flight/GhostTransport Flight/GhostPhone Flight/GhostSpeed Flight/GhostMac Flight/Localization
test:
	@$(MAKE) --no-print-directory -j8 $(parts)
$(parts):
	@bash Tests/$@.sh
ui:
	bash Tests/Flight/run.sh
extended:
	bash Tests/Flight/Assets.sh
	bash Tests/Flight/Applications.sh
	bash Tests/Flight/NativeImage.sh
	bash Tests/Flight/NativeReach.sh
