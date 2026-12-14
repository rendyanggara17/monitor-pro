APP = build/MonitorPro.app

.PHONY: all run cli clean install

all:
	@chmod +x build.sh
	@./build.sh

run: all
	@open "$(APP)"

cli: all
	@"$(APP)/Contents/MacOS/MonitorPro" list

install: all
	@osascript -e 'tell application id "local.monitorpro" to quit' >/dev/null 2>&1 \
		|| pkill -f "MonitorPro.app/Contents/MacOS/MonitorPro" || true
	@sleep 1
	@rm -rf /Applications/MonitorPro.app
	@ditto "$(APP)" /Applications/MonitorPro.app
	@echo "Installed: /Applications/MonitorPro.app"

clean:
	@rm -rf build
