# Build = copy the app folder into Assetto Corsa's Lua apps dir so CSP can hot-reload it.
# Override on the command line if AC lives elsewhere:
#   make build AC_APPS="D:/Games/assettocorsa/apps/lua"

APP_NAME := LFMAutoReport
AC_APPS  ?= C:/Program Files (x86)/Steam/steamapps/common/assettocorsa/apps/lua
SRC      := $(CURDIR)/$(APP_NAME)
DEST     := $(AC_APPS)/$(APP_NAME)

# Recipes go through PowerShell so they behave the same whether make uses sh or cmd.
# Keep '$' out of the PowerShell strings: sh would expand it inside the double quotes.
PS := powershell -NoProfile -ExecutionPolicy Bypass -Command

.PHONY: build clean

build:
	$(PS) "if (Test-Path -LiteralPath '$(DEST)') { Remove-Item -LiteralPath '$(DEST)' -Recurse -Force -ErrorAction Stop }; Copy-Item -LiteralPath '$(SRC)' -Destination '$(DEST)' -Recurse -ErrorAction Stop; Write-Host 'Installed $(APP_NAME) -> $(DEST)'"

clean:
	$(PS) "if (Test-Path -LiteralPath '$(DEST)') { Remove-Item -LiteralPath '$(DEST)' -Recurse -Force; Write-Host 'Removed $(DEST)' }"
