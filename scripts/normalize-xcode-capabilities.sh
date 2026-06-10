#!/bin/zsh
set -euo pipefail

project_file="LMStudioStatus.xcodeproj/project.pbxproj"

/usr/bin/perl -0pi -e 's/SystemCapabilities = "\[\\"com\.apple\.ApplicationGroups\\": \[\\"enabled\\": 1\]\]";/SystemCapabilities = {\n\t\t\t\t\t\tcom.apple.ApplicationGroups = {\n\t\t\t\t\t\t\tenabled = 1;\n\t\t\t\t\t\t};\n\t\t\t\t\t};/g' "$project_file"