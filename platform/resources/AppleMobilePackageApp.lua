------------------------------------------------------------------------------
--
-- This file is part of the Solar2D game engine.
-- For overview and more information on licensing please refer to README.md 
-- Home page: https://github.com/coronalabs/corona
-- Contact: support@Solar2D.com
--
------------------------------------------------------------------------------

----
---- Complete build of an Apple mobile app by merging local project assets with app built
---- on Corona servers.
----

local json = require('json')
local lfs = require('lfs')

-- defines modifyPlist()
local CoronaPListSupport = require("CoronaPListSupport")
local captureCommandOutput = CoronaPListSupport.captureCommandOutput
local IOSPackageSupport = require("IOSPackageSupport")
local TVOSPackageSupport = require("TVOSPackageSupport")

local xcodetoolhelper = nil
local platformConfig = nil
local platformSupport = nil

local platformConfigs = {
	ios = {
		name = "iOS",
		settingsKey = "ios",
		deviceSDK = "iphoneos",
		simulatorSDK = "iphonesimulator",
		developerPlatform = "iPhoneOS",
		targetDevices = { "iphone", "ipad" },
		appIcon = "AppIcon",
		extensionFilesDirectory = "iOSAppxFiles",
	},
	tvos = {
		name = "tvOS",
		settingsKey = "tvos",
		deviceSDK = "appletvos",
		simulatorSDK = "appletvsimulator",
		developerPlatform = "AppleTVOS",
		targetDevices = { "tv" },
		appIcon = "AppIconTV",
		launchImage = "LaunchImageTV",
		extensionFilesDirectory = "tvOSAppxFiles",
	},
}

local platformSupports = {
	ios = IOSPackageSupport,
	tvos = TVOSPackageSupport,
}

function configureAppleMobilePackager( platformName, minimumDeploymentTarget )
	platformConfig = assert(platformConfigs[platformName], "Unsupported Apple mobile platform: " .. tostring(platformName))
	platformSupport = assert(platformSupports[platformName], "Missing Apple mobile support module: " .. tostring(platformName))
	platformConfig.minimumDeploymentTarget = assert(minimumDeploymentTarget, "Missing deployment target for " .. platformConfig.name)
end

local function getPlatformSettings( options )
	return options.settings and options.settings[platformConfig.settingsKey]
end

local function isSimulatorBuild( options )
	return options.sdkType == platformConfig.simulatorSDK
end

-- Double quote a string escaping backslashes and any double quotes
local function quoteString( str )
	str = str:gsub('\\', '\\\\')
	str = str:gsub('"', '\\"')
	return "\"" .. str .. "\""
end

local function makepath( inPath, ... )
	local path = inPath or ""

	for p=1, select('#', ...) do
		local arg = select(p, ...)

		path = path .. "/"
		path = path .. arg
	end

	path = path:gsub('/+', '/')
	return path
end

local function createTemporaryDirectory( prefix )
	local directory = captureCommandOutput("mktemp -d -t " .. prefix)
	local basename = directory and directory:match("([^/]+)$")
	local expectedBasenamePrefix = prefix .. "."

	-- macOS treats the argument to `mktemp -t` as a prefix and appends
	-- a dot followed by random characters.
	if not basename
		or basename:sub(1, string.len(expectedBasenamePrefix)) ~= expectedBasenamePrefix
		or lfs.attributes(directory, "mode") ~= "directory"
	then
		return nil, "Problem with temporary directory: " .. tostring(directory)
	end

	return directory
end

local function setStatus( msg )
	print( "Building: " .. msg )
end

--------------------------------------------------------------------------------
-- isAlpha
--
-- val = ASCII character
--
-- Returns true if alpha character, otherwise false
--------------------------------------------------------------------------------

local function isAlpha( val )

	if val >= "A" and val <= "Z" then
		return true
	end

	if val >= "a" and val <= "z" then
		return true
	end

	return false	-- not Alpha

end

--------------------------------------------------------------------------------
-- isNumber
--
-- val = ASCII character
--
-- Returns true if number, otherwise false
--------------------------------------------------------------------------------

local function isNumber( val )

	if val >= "0" and val <= "9" then
		return true
	end

	return false	-- not number

end

--------------------------------------------------------------------------------
-- isNumber
--
-- val = ASCII character
-- allowDots = true if dots are allowed
--
-- Returns true if number, otherwise false
--------------------------------------------------------------------------------

local function isDotDash( val, allowDots )

	local char2 = "-"		-- default is to not test for dot

	if allowDots then
		char2 = "."		-- test for dot
	end

	if val == "-" or val == char2 then
		return true
	end

	return false	-- not dot or dash

end

--------------------------------------------------------------------------------
-- sanitize Bundle ID STring
--
-- bundleStr = Bundle string
-- allowDots = true to allow dots in name, otherwise dots converted to dash
--
-- Returns validated Bundle ID string
--
-- This code is used to convert non-alphanumeric (except dash and maybe dot)
-- into dashes for a valid bundle ID.
-- "com.example.Tom's App_Name" returns as "com.example.Tom-s-App-Name"
-- Refer RFC1034 for string specification which is needed to match Xcode (and Apple)
--------------------------------------------------------------------------------

local function sanitizeBundleString( bundleStr, allowDots )

	local newBundleStr	= ""	-- new string

	local val

	for i = 1, string.len( bundleStr ) do
		val = string.sub( bundleStr, i, i )

		if isAlpha( val ) then
			newBundleStr = newBundleStr .. val
		elseif isNumber( val ) then
			newBundleStr = newBundleStr .. val
		elseif isDotDash( val, allowDots ) then
			newBundleStr = newBundleStr .. val
		else
			newBundleStr = newBundleStr .. "-"
		end

	end -- do

	return newBundleStr

end


--------------------------------------------------------------------------------
local function getCopyResourcesScript( src, dst, should_preserve, options )

	-- Generate a script to copy the project's assets to the built app
	-- rsync is used to speed up building apps with very large numbers of assets
	--
	-- rsync flags:
	--             --delete-excluded       also delete excluded files from dest dirs
	--             --exclude=PATTERN       exclude files matching PATTERN
	--             --delete                delete extraneous files from dest dirs
	--             --force                 force deletion of dirs even if not empty
	--             --prune-empty-dirs      prune empty directory chains from file-list
	--             --human-readable        output numbers in a human-readable format
	--             --recursive             recurse into directories
	--             --links                 copy symlinks as symlinks
	--             --copy-unsafe-links	   copy external symlinked files to destination
	--             --hard-links            preserve hard links
	--             --times                 preserve times
	--             --perms                 preserve permissions (needed by next option)
	--             --chmod                 specify base level permissions (prevents us generating bad apps)
	--   debug:
	--             --verbose
	--             --itemize-changes       output a change-summary for all updates
	--
	local script = [==[
	exec 2>&1
	# rsync goes haywire if either the source or destination are empty
	if [ -z "$SRC_DIR" -o -z "$DST_DIR" ]
	then
		echo "AppleMobilePackageApp: invalid SRC_DIR or DST_DIR for rsync"
		exit 1
	fi

	rsync {{DEBUG_FLAGS}} -r --times --delete-excluded {{EXCLUDED_FILES}} {{EXCLUDE_LUA_AND_BUILD_SETTINGS}} --exclude="**/.*"  --delete --prune-empty-dirs --links --copy-unsafe-links --hard-links --perms --chmod="Da+rx,Fa+r" --human-readable "$SRC_DIR/" "$DST_DIR"

	# run pngcrush appropriately
	if [ "$SHOULD_PRESERVE" == "NO" ]
	then
		COPYPNG=$(xcrun -f copypng)
		find "$DST_DIR" -name '*.png' -exec "$COPYPNG" -compress {} {}.copypng \; -exec mv {}.copypng {} \;
	fi
]==]

	local excludedFilesSh = ""

	if options and options.settings then
		-- Generate shell code from the excludeFiles entry in build.settings
		if options.settings.excludeFiles then
			-- we have actual files to exclude
			print("Excluding specified files from build: ")
			for platform,excludes in pairs(options.settings.excludeFiles) do
				if platform == "all" or platform == platformConfig.settingsKey then
					for index,pattern in ipairs(excludes) do
						print("   excluding: "..pattern)
						pattern = pattern:gsub("'", "'\\''") -- quote single quotes
						excludedFilesSh = excludedFilesSh .. " --exclude='" .. pattern .."'"
					end
				end
			end
		end
	end

	local args = ""

	args = args.."set -x\n"

	args = args.."SRC_DIR="..src.."\n"

	args = args.."DST_DIR="..dst.."\n"

	if not should_preserve then
		args = args.."SHOULD_PRESERVE=NO\n"
	end

	-- Replace the placeholders in the script with the generated code (or an empty string if there was none)
	local debugFlags = "-v --itemize-changes"
	script = script:gsub("{{EXCLUDED_FILES}}", excludedFilesSh)
	script = script:gsub("{{EXCLUDE_LUA_AND_BUILD_SETTINGS}}", "--exclude='*.lua' --exclude='build.settings'")
	script = script:gsub("{{DEBUG_FLAGS}}", debugFlags)

	script = args .. script

	print("getCopyResourcesScript: ".. script)

	return script
end

--------------------------------------------------------------------------------
local function getCodesignScript( entitlements, path, identity, developerBase )

	codesign_allocate = xcodetoolhelper['codesign_allocate']
	codesign = xcodetoolhelper['codesign']

    -- Remove any extended macOS attributes from files in the bundle because
    -- codesign doesn't like them
    local removeXattrs = "/usr/bin/xattr -cr "..quoteString(path) .." && "

	-- quote for spaces
	codesign_allocate = quoteString(codesign_allocate)
	codesign = quoteString(codesign)
	developerBase = quoteString(developerBase)

	local devbase_shell = "DEVELOPER_BASE="..developerBase.."\n"
	local export_path = "export PATH=\"$DEVELOPER_BASE/Platforms/" .. platformConfig.developerPlatform .. ".platform/Developer/usr/bin:$DEVELOPER_BASE/usr/bin:/usr/bin:/bin:/usr/sbin:/sbin\"\n"

	local script = 'export CODESIGN_ALLOCATE=' .. codesign_allocate .. '\n'

	local quotedpath = quoteString( path )
	local cmd = removeXattrs .. codesign .. " --verbose -f -s "..quoteString(identity).." --entitlements "..entitlements.." "..quotedpath

	-- print("getCodesignScript: codesign: ".. codesign)
	-- print("getCodesignScript: codesign_allocate: ".. codesign_allocate)
	-- print("getCodesignScript: ".. devbase_shell .. export_path .. script .. cmd)
	return devbase_shell .. export_path .. script .. cmd
end

local function fileExists( filename )
	local f = io.open( filename, "r" )
	if ( f ) then
		io.close( f )
	end
	return ( nil ~= f )
end



local function getCodesignFrameworkScript( path, identity, developerBase )

	local codesign_framework = xcodetoolhelper['codesign_framework']

	-- Remove any extended macOS attributes from files in the bundle because
	-- codesign doesn't like them
	local removeXattrs = "/usr/bin/xattr -cr "..quoteString(path) .." && "

	-- quote for spaces
	codesign_framework = quoteString(codesign_framework)
	developerBase = quoteString(developerBase)

	local exports_shell = 'export DEVELOPER_BASE='..developerBase..'\n'
							.. 'export CODE_SIGNING_REQUIRED="YES"\n'
							.. 'export EXPANDED_CODE_SIGN_IDENTITY='..quoteString(identity)..'\n'
							.. 'export BUILT_PRODUCTS_DIR='..quoteString(path)..'\n'
							.. 'export FRAMEWORKS_FOLDER_PATH=Frameworks\n'

	local cmd = removeXattrs .. codesign_framework

	-- print("getCodesignFrameworkScript: codesign_framework: ".. codesign_framework)
	-- print("getCodesignFrameworkScript: ".. exports_shell .. cmd)
	return exports_shell .. cmd
end

--------------------------------------------------------------------------------

function runScript( script, debugLevel )
	local errMsg = nil

	print("Running: ".. tostring(script))

	-- Run the command capturing any output
	local tmpFile = os.tmpname()
	local exitCode = os.execute( '( ' .. script .. ' ) 2>' .. tmpFile )

	if exitCode ~= 0 then
		print("ERROR: build command failed: ".. script)
		-- divide exitcode by 256 to work around Lua bug
		print("ERROR: with exit code ".. (exitCode / 256) .." and output: ")
		errMsg = captureCommandOutput( "cat " .. tmpFile )
		print( errMsg )
	end

	os.remove( tmpFile )

	return exitCode, errMsg
end

--------------------------------------------------------------------------------

-- check if app has any appx in app folder
local function checkAppHasAPPX( appPath )
	local pluginsPath = appPath:gsub('["\']', "") .. "/PlugIns"

	-- Check if PlugIns folder exists
	if lfs.attributes(pluginsPath, "mode") == "directory" then

		-- Find .appex files inside PlugIns
		for file in lfs.dir(pluginsPath) do
			if file:match("%.appex$") then
				return true
			end
		end
	else
		return false
	end
end

--------------------------------------------------------------------------------

-- Assumes pwd is same as this script's directory

local templateXcent = [[
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>application-identifier</key>
	<string>{{APPLICATION_IDENTIFIER}}</string>
	<key>keychain-access-groups</key>
	<array>
		<string>{{APPLICATION_IDENTIFIER}}</string>
	</array>
{{OTHER_OPTIONS}}
{{BETA_REPORTS_ACTIVE}}
{{GET_TASK_ALLOW}}
{{CUSTOM_ENTITLEMENTS}}
</dict>
</plist>
]]

local templateBetaReportsActive = [[
	<key>beta-reports-active</key>
	<{{BETA_REPORTS}}/>]]

local templateGetTaskAllow = [[
	<key>get-task-allow</key>
	<{{GET_TASK}}/>]]

local templateOtherOptions = [[
	<key>aps-environment</key>
    <string>{{PUSH_ENVIRONMENT}}</string>]]

local function generateXcent( options )
	-- Skip/escape if there is no signingIdentity (e.g. Xcode Simulator)
	if not options.signingIdentity then
		return
	end
	

	local filename = options.tmpDir .. "/entitlements.xcent"
	local outFile = assert( io.open( filename, "wb" ) )

	local data = templateXcent

	-- Set "get-task-allow" to the same value as in the provisioning profile
	local get_task_allow_setting = captureCommandOutput("security cms -D -i '".. options.mobileProvision .."' | plutil -extract Entitlements.get-task-allow raw -o - -")
	print("get_task_allow_setting: ".. tostring(get_task_allow_setting))
	if get_task_allow_setting ~= "" then
		templateGetTaskAllow, numMatches = string.gsub( templateGetTaskAllow, "{{GET_TASK}}", get_task_allow_setting )
		assert( numMatches == 1 )
		data, numMatches = string.gsub( data, "{{GET_TASK_ALLOW}}", templateGetTaskAllow )
		assert( numMatches == 1 )
	else
		-- Remove the substition marker
		data, numMatches = string.gsub( data, "{{GET_TASK_ALLOW}}", "" )
		assert( numMatches == 1 )
	end

	-- We can only put things in the .xcent file that are in the provisioning profile.  Current distribution profiles all have "beta-reports-active"
	-- but older ones do not and while it's generally set to true if present, this isn't relied upon
	local beta_reports_active_setting = captureCommandOutput("security cms -D -i '".. options.mobileProvision .."' | plutil -p - | fgrep 'beta-reports-active'")
	print("beta_reports_active_setting: ".. tostring(beta_reports_active_setting))

	local platformSettings = getPlatformSettings(options) or {}
	if beta_reports_active_setting ~= "" and platformSettings.betaReportsEnabled == true then
		-- set the value appropriately
		if nil ~= string.find( beta_reports_active_setting, "1", 1, true ) then
			templateBetaReportsActive, numMatches = string.gsub( templateBetaReportsActive, "{{BETA_REPORTS}}", "true" )
			assert( numMatches == 1 )
		else
			templateBetaReportsActive, numMatches = string.gsub( templateBetaReportsActive, "{{BETA_REPORTS}}", "false" )
			assert( numMatches == 1 )
		end
		data, numMatches = string.gsub( data, "{{BETA_REPORTS_ACTIVE}}", templateBetaReportsActive )
		assert( numMatches == 1 )
	else
		-- Remove the substition marker
		data, numMatches = string.gsub( data, "{{BETA_REPORTS_ACTIVE}}", "" )
		assert( numMatches == 1 )
	end

	local numMatches = 0
	data, numMatches = string.gsub( data, "{{APPLICATION_IDENTIFIER}}", options.appid )	
	assert( numMatches == 2 )

	local otherOptions = "" -- default is to assume no other options exist
	if ( "string" == type( options.pushEnvironment ) ) then
		otherOptions, numMatches = string.gsub( templateOtherOptions, "{{PUSH_ENVIRONMENT}}", options.pushEnvironment )
		assert( numMatches == 1 )
	end

	data, numMatches = string.gsub( data, "{{OTHER_OPTIONS}}", otherOptions )
	assert( numMatches == 1 )


	local generatedEntitlements = CoronaPListSupport.generateEntitlements(options.settings, platformConfig.settingsKey, options.mobileProvision)
	data, numMatches = string.gsub( data, "{{CUSTOM_ENTITLEMENTS}}", generatedEntitlements )
	assert( numMatches == 1 )

--[[
	local len = string.len( data )
	local lenHex = string.format( "%08x", len )

	local head = string.char( tonumber( 0xFA ), tonumber( 0xDE ), tonumber( 0x71 ), tonumber( 0x71 ) )
	data = string.gsub( data, "HEAD", head )

	-- translate 8 digit hex number into 4 raw bytes
	lenHex = string.char(	tonumber( lenHex:sub( 1, 2 ), 16 ),
							tonumber( lenHex:sub( 4, 4 ), 16 ),
							tonumber( lenHex:sub( 5, 6 ), 16 ),
							tonumber( lenHex:sub( 7, 8 ), 16 ) )

	assert( lenHex:len() == 4 )
	data = string.gsub( data, "LEN0", lenHex )
--]]
	outFile:write(data)
	assert( outFile:close() )

	print( "Created XCENT: " .. filename );

	runScript("cat "..filename)
	-- reset variables
	templateGetTaskAllow = [[
	<key>get-task-allow</key>
	<{{GET_TASK}}/>]]
	templateBetaReportsActive = [[
	<key>beta-reports-active</key>
	<{{BETA_REPORTS}}/>]]
	templateOtherOptions = [[
	<key>aps-environment</key>
	<string>{{PUSH_ENVIRONMENT}}</string>]]
end


-- xcprivacy
local templateXcprivacy = [[
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
{{CUSTOM_XCPRIVACY}}
</dict>
</plist>
]]
local function generateXcprivacy( options )
	local filename = options.tmpDir .. "/PrivacyInfo.xcprivacy"
	local outFile = assert( io.open( filename, "wb" ) )

	local data = templateXcprivacy

	local generatedPrivacy = CoronaPListSupport.generateXcprivacy(options.settings, platformConfig.settingsKey)
	if(  generatedPrivacy and generatedPrivacy ~= "" ) then
		data, numMatches = string.gsub( data, "{{CUSTOM_XCPRIVACY}}", generatedPrivacy )
		assert( numMatches == 1 )
	end

	outFile:write(data)
	assert( outFile:close() )

	print( "Created XCPRIACY: " .. filename );

	if debugBuildProcess and debugBuildProcess ~= 0 then
		runScript("cat "..filename)
	end
end


--
-- generateFiles
--
-- Create the .xcent, .xcprivacy, and Info.plist files
--
-- returns an error message or nil on success
--
local function generateFiles( options )
	local result = nil

	result = generateXcprivacy( options )
	if result then
		return result
	end

	result = generateXcent( options )
	if result then
		return result
	end

	result = CoronaPListSupport.modifyPlist( options )
	if result then
		return result
	end

	return result
end

-- True for Ad Hoc or Store builds
local function isBuildForDistribution( options )
	if not options.signingIdentityName then
		return false
	end

	local retval = string.match( options.signingIdentityName, "iPhone Distribution" ) or string.match( options.signingIdentityName, "Apple Distribution" )
	if retval then
		return true
	else
		return false
	end
end

-- helper function to figure out if building for App Store distribution
-- returns true or false
local function isBuildForAppStoreDistribution( options )

	if not options.signingIdentityName then
		return false
	end

	local retval = string.match( options.signingIdentityName, "iPhone Distribution" ) or string.match( options.signingIdentityName, "Apple Distribution" )
	if retval then
		-- Adhoc profiles have a 'ProvisionedDevices' section, pure distribution profiles do not
		local hasProvisionedDevices = captureCommandOutput("security cms -D -i '".. options.mobileProvision .."' | fgrep -c 'ProvisionedDevices'")
		if hasProvisionedDevices == "0" then
			return true
		else
			return false
		end
	else
		return false
	end
end

-- this function moves files from main bundle to target OnDemandResources directory
local function generateOdrFileStructure(bundleDir, destDir, odr, appBundleId)
	local err = nil
	if type(odr) ~= "table" then
		return " 'onDemandResources' should be array of tables with tag and resource fields."
	end

	for i = 1,#odr do
		local tag, resource = odr[i].tag, odr[i].resource
		if type(tag)=="string" and type(resource)=="string" then
			local tagBundle = appBundleId .. "." .. tag
			local script = 'SRC_DIR='..quoteString(bundleDir) ..'\n'
			script = script ..'DST_DIR='..quoteString(destDir) .. '\n'
			script = script .. 'BNDL_DIR="$DST_DIR/' .. tagBundle .. '.assetpack"\n'
			script = script .. 'BNDL_REL_SRC="' .. resource .. '"\n'
			script = script .. [==[
BSF="$(dirname "$BNDL_REL_SRC")"
/bin/mkdir -p "$BNDL_DIR/$BSF"
/bin/mv "$SRC_DIR"/"$BNDL_REL_SRC" "$BNDL_DIR/$BSF/"
]==]
			local result, errMsg = runScript( script )
			if result ~= 0 then
				return "error running script " .. tostring(errMsg)
			end

		else
			return " invalid On-Demand Resources Entry: " .. json.encode(odr[i]) .. "; 'onDemandResources' should be array of tables with tag and resource fields."
		end
  end
  return nil
end

---------------------------------------------------------------------------------
-- getCodesignAPPXScriptAndPackage 
local function getCodesignAPPXScriptAndPackage(path, identity, entitlements, developerBase, bundleId, isBuildForDistribution, tempDir, srcAssets, appId)
    local codesign_allocate = xcodetoolhelper['codesign_allocate']
    local codesign = xcodetoolhelper['codesign']

    local tempEntitlements = quoteString(entitlements)
    local appxPath = path:gsub('["\']', "") .. "/PlugIns"
    local removeXattrs = "/usr/bin/xattr -cr " .. quoteString(appxPath)

    -- Ensure paths are shell safe
    codesign_allocate = quoteString(codesign_allocate)
    codesign = quoteString(codesign)
    developerBase = quoteString(developerBase)

    local devbase_shell = "DEVELOPER_BASE=" .. developerBase .. "\n"
    local export_path = "export PATH=\"$DEVELOPER_BASE/Platforms/" .. platformConfig.developerPlatform .. ".platform/Developer/usr/bin:$DEVELOPER_BASE/usr/bin:/usr/bin:/bin:/usr/sbin:/sbin\"\n"
    local script = 'export CODESIGN_ALLOCATE=' .. codesign_allocate .. '\n'
    local cmd = removeXattrs

    if lfs.attributes(appxPath, "mode") == "directory" then
        for file in lfs.dir(appxPath) do
            if file:match("%.appex$") then
                local appexPath = appxPath .. "/" .. file
                local infoPlist = quoteString(appexPath .. "/Info.plist")

                local getBundleIdCmd = "/usr/bin/plutil -extract CFBundleIdentifier xml1 -o - " .. infoPlist ..
                                       " | sed -n 's/.*<string>\\(.*\\)<\\/string>.*/\\1/p' | awk -F'.' '{print $NF}'"
                local bundleIdOutput = io.popen(getBundleIdCmd):read("*a"):gsub("%s+", "")

                -- Set new Bundle ID
                local setBundleIdCmd = "newBundleId=\"" .. bundleId .. "." .. bundleIdOutput .. "\" && " ..
                                       "/usr/bin/plutil -replace CFBundleIdentifier -string \"$newBundleId\" " .. infoPlist
                runScript(setBundleIdCmd)

                local appxSrcFiles = srcAssets:gsub('["\']', "") .. "/" .. platformConfig.extensionFilesDirectory .. "/" .. bundleIdOutput .. "/"
                local selectedProvision = isBuildForDistribution and
                                          (appxSrcFiles .. "embedded.mobileprovision") or
                                          (lfs.attributes(appxSrcFiles .. "embedded_dev.mobileprovision", "mode") == "file" and
                                          appxSrcFiles .. "embedded_dev.mobileprovision" or
                                          appxSrcFiles .. "embedded.mobileprovision")

                -- Handle config.lua if present
                local config = {}
                local customSettingsFile = appxSrcFiles .. "config.lua"
                if fileExists(customSettingsFile) then
                    local chunk = loadfile(customSettingsFile)
                    if chunk then
                        local ok, result = pcall(chunk)
                        if ok and type(result) == "table" then
                            config = result
                        end
                    end
                end

                -- Apply plist changes if defined
                if config.plist and fileExists(infoPlist:gsub('["\']', "")) then
                    local plistResult = CoronaPListSupport.modifyPlist({
                        settings = { [platformConfig.settingsKey] = { plist = config.plist } },
                        appBundleFile = quoteString(appexPath),
                        targetPlatform = platformConfig.name
                    })
                    if plistResult then print("Error modifying Info.plist: " .. plistResult) end
                end

                -- Generate entitlements
                local entitlementsFilePath = tempDir .. "/" .. bundleIdOutput
                runScript("mkdir -p " .. quoteString(entitlementsFilePath))
				local teamId = appId:match("^(.-)%.")
                local entitlementsAppx = config.entitlements or {}
                local result = generateXcent({
                    appid = teamId.."."..bundleId .. "." .. bundleIdOutput,
                    mobileProvision = selectedProvision,
                    tmpDir = entitlementsFilePath,
                    signingIdentity = identity,
                    settings = { [platformConfig.settingsKey] = { entitlements = entitlementsAppx } }
                })

                if result then
                    print("Error generating entitlements: " .. result)
                end

                entitlementsFilePath = quoteString(entitlementsFilePath .. "/entitlements.xcent")
                tempEntitlements = entitlementsFilePath

                -- Copy embedded.mobileprovision
                if lfs.attributes(selectedProvision, "mode") == "file" then
                    local copyCmd = "cp " .. quoteString(selectedProvision) .. " " ..
                                    quoteString(appexPath .. "/embedded.mobileprovision")
                    runScript(copyCmd)
                else
                    print("Warning: missing provisioning profile for " .. bundleIdOutput)
                end

                -- Append codesign command
                cmd = cmd .. " && " .. codesign .. " --force --sign " .. quoteString(identity) ..
                      " --entitlements " .. tempEntitlements .. " " .. quoteString(appexPath)
            end
        end
    end

    return devbase_shell .. export_path .. script .. cmd
end


-- generates plists for ODR resources. One describing each bundle and some in app bundle to aggregate them
local function generateOdrPlists (bundleDir, odrDir, odr, appBundleId)

	odrDir = odrDir .. "/"

  local tagPacks = {}
  local packResources = {}
	-- still to figure out how to create self hosted ODR. Uncomment related lines to generate AssetPackManifestTemplate.plist
  -- local resources = {}

  -- first generate individual bundles Info.plist
  local c = 1
	for i = 1,#odr do
		local tag, resource = odr[i].tag, odr[i].resource
    local assetBundleDir = odrDir .. appBundleId .. "." .. tag .. '.assetpack'
    local plistPath = assetBundleDir .. '/Info.plist'
    local packBundleId = string.format(appBundleId .. ".asset-pack-%013d", c)
    c = c+1

    tagPacks[tag] = {NSAssetPacks={packBundleId}}
    packResources[packBundleId] = {resource}
    -- resources[#resources+1] = {
    --   URL="http://127.0.0.1" .. assetBundleDir,
    --   uncompressedSize=tonumber(captureCommandOutput('find "'.. assetBundleDir .. '" -type f -exec ls -l {} \\; | awk \'{sum += $5} END {print sum}\'')) or 0,
    --   primaryContentHash={
    --     hash=captureCommandOutput('stat -f"%Sm" -t "%F %T.000" "' .. assetBundleDir .. '"' ),
    --     strategy="modtime"
    --   },
    --   bundleKey=packBundleId,
    --   isStreamable=true,
    -- }

    local f = io.open(plistPath, "w")
		if not f then
			return "unable to create ODR file " .. plistPath
		end
		local resultBundle = {CFBundleIdentifier=packBundleId,Tags={tag}}
		if odr[i].type == "prefetch" then
			resultBundle.Priority = 0.5
		elseif odr[i].type == "install" then
			resultBundle.Priority = 1
		end
    f:write(json.encode(resultBundle))
    f:close()
    local result, errMsg = runScript( '/usr/bin/plutil -convert binary1 '..quoteString(plistPath) )
		if result ~= 0 then
			return "plutil error: " .. errMsg
		end
  end

  -- now aggregate them into OnDemandResources.plist
  local plistPath = bundleDir .. "/OnDemandResources.plist"
  local f = io.open(plistPath, "w")
	if not f then
		return "unable to create ODR file " .. plistPath
	end
  f:write(json.encode( {NSBundleResourceRequestTags=tagPacks, NSBundleResourceRequestAssetPacks=packResources} ))
  f:close()
	local result, errMsg = runScript( '/usr/bin/plutil -convert binary1 '..quoteString(plistPath) )
	if result ~= 0 then
		return "plutil error: " .. errMsg
	end


  -- -- AssetPackManifestTemplate.plist for self hosted ODRs
  -- local plistPath = bundleDir .. "/AssetPackManifestTemplate.plist"
  -- local f = io.open(plistPath, "w")
	-- if not f then
	-- 	return "Error while creating ODR file: " .. plistPath
	-- end
  -- f:write(json.encode( {resources=resources} ))
  -- f:close()
	-- local result, errMsg = runScript( 'plutil -convert binary1 '..quoteString(plistPath) )
	-- if result ~= 0 then
	-- 	return errMsg
	-- end

end

-- this will generate script for signing each bundle individually
local function generateOdrCodesign(destDir, odr, appBundleId, identity, developerBase)

	local codesign_allocate = xcodetoolhelper['codesign_allocate']
	local codesign = xcodetoolhelper['codesign']

	-- quote for spaces
	codesign_allocate = quoteString(codesign_allocate)
	codesign = quoteString(codesign)
	developerBase = quoteString(developerBase)

	local devbase_shell = "export DEVELOPER_BASE="..developerBase.."\n"
	local export_path = "export PATH=\"$DEVELOPER_BASE/Platforms/" .. platformConfig.developerPlatform .. ".platform/Developer/usr/bin:$DEVELOPER_BASE/usr/bin:/usr/bin:/bin:/usr/sbin:/sbin\"\n"

	local allocate_script = 'export CODESIGN_ALLOCATE=' .. codesign_allocate .. '\n\n'

	for i = 1,#odr do
		local script = devbase_shell .. export_path .. allocate_script
		local tag, resource = odr[i].tag, odr[i].resource
		local quotedpath = quoteString(makepath(destDir,appBundleId .. "." .. tag .. ".assetpack"))
		script = script .. codesign .. " --verbose -f -s "..quoteString(identity).." "..quotedpath .. "\n"
		local result, errMsg = runScript( script )
		if result ~= 0 then
			return " codesigning error for  " .. tostring(resource) .. ": "..tostring(errMsg)
		end
	end
  return nil
end

--
-- prePackageApp
--
-- Copy the assets from the project directory to the app bundle
--
-- returns an error message or nil on success
--
local function prePackageApp( bundleDir, options )

	-- If "skipPNGCrush" is specified in the build.settings then set "should_preserve" to its value by default
	local platformSettings = getPlatformSettings(options)
	local should_preserve = (platformSettings and platformSettings.skipPNGCrush) or false

	if isSimulatorBuild(options) then
		should_preserve = true
	end

	-- On developer builds, we also skip pngcrush
	if not should_preserve then
		local isDeveloperBuild = not isBuildForDistribution( options )
		if isDeveloperBuild then
			should_preserve = true
		end
	end

	platformSupport.validateSettings(options)

	setStatus("Copying app resources")
	local result, errMsg = runScript( getCopyResourcesScript( quoteString( options.srcAssets ), quoteString(bundleDir), should_preserve, options ))

	if result ~= 0 then
		return "ERROR: copying resources failed: "..tostring(errMsg)
	end

	return nil
end

--
-- packageApp
--
-- Sign the app and create the IPA (if required)
--
-- returns an error message or nil on success
--
local function packageApp( options )
	-- Introducing an unquoted string because we should be quoting as the final set after appending strings, not before.
	-- See casenum: 1008
	local appBundleFileUnquoted = makepath(options.dstDir, options.dstFile) .. ".app"
	-- Quoting should happen around the final string, otherwise you get quotes in multiple places which might not be what you expect.
	local appBundleFile = quoteString( appBundleFileUnquoted )

	local developerRoot = options.sdkRoot or "/Applications/Xcode.app/Contents/Developer"
	local builtForAppStore = isBuildForAppStoreDistribution( options )
	local platformSettings = getPlatformSettings(options)

	-- package on demand resources
	local odrOutputDir = nil
	if platformSettings and platformSettings.onDemandResources and isBuildForAppStoreDistribution(options) then
		setStatus("Generating On-Demand Resource bundles")
		local odrData = platformSettings.onDemandResources

		-- step 1: move resources into appropriate folders
		odrOutputDir = captureCommandOutput('mktemp -d -t CLtmpXXXXXX_ODR') .. "/OnDemandResources"
		local errMsg = generateOdrFileStructure(appBundleFileUnquoted, odrOutputDir, odrData, options.bundleid)
		if errMsg then
			return "ERROR: error while copying On-Demand Resources: " .. tostring(errMsg)
		end

		-- step 2: generate necessary Plists
		errMsg = generateOdrPlists(appBundleFileUnquoted, odrOutputDir, odrData, options.bundleid)
		if errMsg then
			return "ERROR: error while generating On-Demand Resources medatada: "..errMsg
		end

		-- step 3: codesign ODRs
		errMsg = generateOdrCodesign(odrOutputDir, odrData, options.bundleid, options.signingIdentity, developerRoot)
		if errMsg then
			return "ERROR: codesignig On-Demand Resources: "..errMsg
		end
	end


	-- bundle swift libraries if required
	local bundleSwiftSupportDir
	local bundleSwiftSupportParentDir
	if options.usesSwift then
		setStatus("Adding Swift support for plugins")

		local bundleOptions = {
			exe=options.bundleexecutable,
			sdkBase=developerRoot,
			app=appBundleFileUnquoted,
			identity=options.signingIdentity,
			platform=platformConfig.deviceSDK
		}
		local sdkVersion = captureCommandOutput("xcrun --sdk " .. platformConfig.deviceSDK .. " --show-sdk-version")
		if not sdkVersion then
			return "Unable to get " .. platformConfig.name .. " SDK version"
		end
		sdkVersion = tonumber(string.match(sdkVersion, '%d+%.?%d*'))
		if not sdkVersion then
			return "Unable to parse SDK version"
		end

		local bundleScript
		if sdkVersion >= 16.4 then
			bundleScript = '$(xcrun -f swift-stdlib-tool) --copy --verbose --scan-executable "{app}/{exe}" --scan-folder "{app}/Frameworks" --platform {platform} --destination "{app}/Frameworks" --strip-bitcode '
		else
			bundleScript = '$(xcrun -f swift-stdlib-tool) --copy --verbose --scan-executable "{app}/{exe}" --scan-folder "{app}/Frameworks" --platform {platform} --toolchain "{sdkBase}/Toolchains/XcodeDefault.xctoolchain" --destination "{app}/Frameworks" --strip-bitcode '
		end

		if isSimulatorBuild(options) then
			bundleOptions.identity = "-"
			bundleOptions.platform = platformConfig.simulatorSDK
		end

		if builtForAppStore then
			-- generate SwiftSupport folder
			local suffix = "_SwiftSupport"
			local ssDir, temporaryDirectoryError = createTemporaryDirectory("CLtmpXXXXXX" .. suffix)
			if temporaryDirectoryError then
				return temporaryDirectoryError
			end
			bundleSwiftSupportParentDir = ssDir
			bundleSwiftSupportDir = ssDir.."/SwiftSupport"
			bundleOptions.SwiftSupport = bundleSwiftSupportDir
			bundleScript = bundleScript .. '--unsigned-destination "{SwiftSupport}" '
		else
			-- just embed swift
			bundleScript = bundleScript .. '--resource-destination "{app}" --resource-library libswiftRemoteMirror.dylib '
		end
		bundleScript = bundleScript .. ' && find "{app}/Frameworks" -iname "libSwift*.dylib" -exec $(xcrun -f lipo) {} -remove arm64e -output {} \\;'

		bundleScript = bundleScript:gsub("({([^}]+)})",
		function(whole,i) return bundleOptions[i] or whole end)

		local result, errMsg = runScript( bundleScript )
		if result ~= 0 then
			errMsg = "ERROR: bundling Swift libraries required by plugins failed: "..tostring(errMsg)
			return errMsg
		end
	end

	--add xcprivacy file to the bundle
	if platformSettings and platformSettings.xcprivacy then
		runScript("cp -v " .. quoteString(options.tmpDir .. "/PrivacyInfo.xcprivacy") .. " " .. quoteString(makepath(appBundleFileUnquoted, "PrivacyInfo.xcprivacy")))
	end
	
	-- bundle is now ready to be signed (don't sign if we don't have a signingIdentity, e.g. Xcode Simulator)
	if options.signingIdentity and not isSimulatorBuild(options) then
		-- codesign embedded frameworks before signing the .app
		local result, errMsg = runScript(getCodesignFrameworkScript(appBundleFileUnquoted, options.signingIdentity, developerRoot))
		if result ~= 0 then
			errMsg = "ERROR: code signing embedded frameworks failed: "..tostring(errMsg)
			return errMsg
		end

		local entitlements = quoteString( options.tmpDir .. "/entitlements.xcent" )
		setStatus("Signing application with "..tostring(options.signingIdentityName))

		-- Code sign embedded app extensions with their own profiles and entitlements.
		if(checkAppHasAPPX(options.appBundleFile)) then
			local result, errMsg = runScript(getCodesignAPPXScriptAndPackage(options.appBundleFile:gsub('["\']', ""), options.signingIdentity, entitlements, developerRoot, options.bundleid, builtForAppStore, options.tmpDir, quoteString(options.srcAssets), options.appid))
			if result ~= 0 then
				errMsg = "ERROR: code signing embedded appx failed: "..tostring(errMsg)
				return errMsg
			end
		end
				

		local result, errMsg = runScript(getCodesignScript(entitlements, appBundleFileUnquoted, options.signingIdentity, developerRoot))

		if result ~= 0 then
			errMsg = "ERROR: code signing failed: "..tostring(errMsg)
			return errMsg
		end

	else
		setStatus("Signing application for Xcode Simulator")
		local nestedCodeScript = "find " .. appBundleFile .. " -depth \\( -type d -name '*.framework' -o -type d -name '*.appex' -o -type f -name '*.dylib' \\) -exec /usr/bin/codesign --force --sign - --timestamp=none {} \\;"
		local result, errMsg = runScript(nestedCodeScript .. " && /usr/bin/codesign --force --sign - --timestamp=none " .. appBundleFile)

		if result ~= 0 then
			errMsg = "ERROR: code signing for Xcode Simulator failed: "..tostring(errMsg)
			return errMsg
		end
	end

	runScript( "chmod 755 " .. appBundleFile )

	-- If building with a distribution identity, create an IPA for App Store upload.
	local appBundleFileIPA = quoteString(makepath(options.dstDir, options.dstFile) .. ".ipa")
	-- remove old IPA for extra cleanliness, even if we are not building a new IPA for distribution (it's stale so let's remove it)
	runScript( "rm -f " .. appBundleFileIPA )

	if builtForAppStore then
		setStatus("Creating application bundle IPA for distribution: ".. appBundleFileIPA)
		local suffix = "_ipa"
		local ipaTmpDir, temporaryDirectoryError = createTemporaryDirectory("CLtmpXXXXXX" .. suffix)
		if temporaryDirectoryError then
			return temporaryDirectoryError
		end

		local mkTmpDirResult, errorMesg = lfs.mkdir(makepath(ipaTmpDir, "Payload"))

		if mkTmpDirResult then
			setStatus("Creating IPA for store submission...")
			-- note we move the app to the "Payload" directory to preserve permissions and for speed which means the .app doesn't exist anymore
			runScript( "mv " .. quoteString(makepath(options.dstDir, options.dstFile..".app")) .." ".. quoteString(makepath(ipaTmpDir, "Payload")) )

			--move odr resources to "Payload" folder
			if odrOutputDir then
				runScript( "mv " .. quoteString(makepath(odrOutputDir)) .." ".. quoteString(makepath(ipaTmpDir, "Payload")) )
			end

			if bundleSwiftSupportDir then
				runScript( "mv " .. bundleSwiftSupportDir .." ".. quoteString(ipaTmpDir) )
			end

			runScript( "cd " .. quoteString(ipaTmpDir) .. "; zip --symlinks -r " .. appBundleFileIPA .. " *" )

			runScript( "rm -r " .. quoteString(ipaTmpDir) )

			if bundleSwiftSupportParentDir then
				runScript( "rm -r " .. quoteString(bundleSwiftSupportParentDir) )
			end
		else
			return "ERROR: failed to create IPA temporary directory '"..ipaTmpDir .."': " ..errorMesg
		end
	end

	return nil
end

--------------------------------------------------------------------------------

local function getNames( name, dstFile, result )
	local err

	result.bundledisplayname = name
	result.bundlename = name
	result.bundleexecutable = dstFile

	return err
end

-- determines appid and bundleid from provision file
-- if wildcard is present, then requires bundlename to be supplied as input
local function getIDs( mobileProvision, result )
	local err

	-- This is really a logic issue but better to gracefully error
	if not mobileProvision or string.len(mobileProvision) == 0 then
		return "Error: missing provision file"
	end

	result.mobileProvision = mobileProvision

	-- Extract app id from provision file
	local data = nil
	local inFile, errorMsg = io.open( mobileProvision, "rb" )
	if inFile then
		data = inFile:read( "*all" )
		inFile:close()
	else
		return "Error: Cannot open '"..mobileProvision.."' for reading ("..tostring(errorMsg)..")"
	end

	if not data or string.len(data) == 0 then
		return "Error: '"..mobileProvision.."' is not a valid provision file"
	end

	local patternPrefix =
		"<key>application%-identifier</key>%s*<string>([%w%.%-]*)"
	local patternWithWildcard = patternPrefix .. "%.%*</string>"
	local patternWithoutWildcard = patternPrefix .. "</string>"
	local appid = string.match( data, patternWithWildcard )
	local usesWildcard = true
	if ( not appid ) then
		usesWildcard = false
		appid = string.match( data, patternWithoutWildcard )
	end

	if ( not appid ) then
		local pattern = patternPrefix .. "</string>"
		local appid= string.match( data, pattern )
		if ( not appid ) then
			--assert( appid )
			err = "Error: Could not obtain application identifier from '"..mobileProvision.."'"
		end
	end

	if ( appid ) then
			local value = appid

		assert( result )

		-- only append if wildcard was used
		if usesWildcard then
			-- Convert the bundlename into alphanumeric and dash characters only
			value = value .. "." .. sanitizeBundleString( result.bundlename, false )
		end

		result.appid = value
		result.bundleid = string.match( value, "[^%.]+%.(.*)" )
	end

	-- Determine push notification aps-environment (default to nil)
	local pattern =
		"<key>aps%-environment</key>%s*<string>([%w]*)</string>"
	local pushEnvironment = string.match( data, pattern )
	result.pushEnvironment = pushEnvironment

	return err
end

function getBundleId( mobileProvision, bundledisplayname, dstFile )
	local options = {}

	local err = getNames( bundledisplayname, dstFile, options )
	if ( not err ) then
		err = getIDs( mobileProvision, options )

		if ( not err ) then
			return options.bundleid
		end
	end

	return nil
end

local function platformSupportContext()
	return {
		captureCommandOutput = captureCommandOutput,
		makepath = makepath,
		minimumDeploymentTarget = platformConfig.minimumDeploymentTarget,
		quoteString = quoteString,
		runScript = runScript,
		setStatus = setStatus,
	}
end

local function buildExe( options )
	return platformSupport.integratePlugins(options, platformSupportContext())
end

--
-- AppleMobilePostPackage
--
-- Process the app bundle return by the build server (including code signing, Info.plist processing, etc)
--
-- returns an error message or nil on success
--
function AppleMobilePostPackage( params )

	local srcAssets = params.srcAssets
	local tmpDir = params.tmpDir
	local dstDir = params.dstDir
	local dstFile = params.dstFile
	local bundledisplayname = params.bundledisplayname
	local bundleversion = params.bundleversion
	local provisionFile = params.provisionFile
	local signingIdentity = params.signingIdentity
	local sdkRoot = params.sdkRoot
	local targetDevice = params.targetDevice
	local targetPlatform = params.targetPlatform
	local verbose = true
	local err = nil
	local result = nil

    -- Make available globally
    xcodetoolhelper = params.xcodetoolhelper

	-- init options
	local options = {
		dstDir=dstDir,
		dstFile=dstFile,
		srcAssets=srcAssets,
		bundleversion=bundleversion,
		signingIdentity=signingIdentity,
		tmpDir=tmpDir,
		sdkRoot=sdkRoot,
		targetDevice=targetDevice,
		targetPlatform=targetPlatform,
		verbose=verbose,
		sdkType=params.sdkType,
	}

	local customSettingsFile = srcAssets .. "/build.settings"
	if ( fileExists( customSettingsFile ) ) then
		local customSettings, msg = loadfile( customSettingsFile )
		if ( customSettings ) then
			local status, msg = pcall( customSettings )
			if status then
				print( "Using additional build settings from: " .. customSettingsFile )
				options.settings = settings
			else
				err = "Warning: Error found in build.settings file:\n\t".. msg
				print(err)
			end
		else
			err = "Warning: Could not load build.settings file:\n\t".. msg
			print(err)
		end
	end
	options.settings = options.settings or {}
	options.settings[platformConfig.settingsKey] = options.settings[platformConfig.settingsKey] or {}

	if ( not err ) then
		err = getNames(bundledisplayname, dstFile, options)
		if ( not err ) then

			-- Special case for no provision profile (e.g. Xcode simulator)
			if not provisionFile then
				options.bundleid = "com.example." .. sanitizeBundleString(bundledisplayname, false)
			else
				err = getIDs( provisionFile, options )
			end
		end
	end

	if ( not err ) then

		options.appBundleFile = quoteString(makepath(dstDir, options.dstFile) .. ".app" )

		runScript( "rm -rf ".. options.appBundleFile .. ".dSYM" )

		-- The server may have removed spaces and/or Unicode characters from the app name, fix it up
		--
		-- We used to look in output.zip to determine what the server might have done to the app name but
		-- as of macOS 10.12 that is no longer reliable due to unzip munging Unicode names
		-- local serverDirName = captureCommandOutput("unzip -Z -1 "..tmpDir.."/output.zip | head -1 | sed -e 's!/$!!'")
		-- local serverAppName = serverDirName:gsub(".app$", "")

		-- default to the name of the project
		local serverDirName = options.dstFile..".app"
		local serverAppName = options.dstFile

		-- the server removes spaces so we do too (this is reversed later on)
		serverDirName = serverDirName:gsub(' ', '')
		serverAppName = serverAppName:gsub(' ', '')

		print("Server dir name: "..tostring(serverDirName))
		print("Server app name: "..tostring(serverAppName) .. " (local name: "..tostring(options.dstFile)..")")

		runScript("mkdir -p "..  quoteString(makepath(dstDir, serverDirName)))

		-- Copy app resources
		result = prePackageApp(makepath(dstDir, serverDirName), options)

		if result then
			return result
		end

		-- extract output.zip into dstDir
		print("Contents of ZIP file from server:")
		runScript( "unzip -l "..tmpDir.."/output.zip" )
		-- uncomment to save a copy of the server zip file
		-- runScript( "cp "..tmpDir.."/output.zip /tmp/" )

		setStatus("Unpacking build with plugins")

		-- The file 'Default-568h@2x.png' is a special case: if there is one in the project,
		-- don't overwrite it with the one from the template
		local zipExtra = ""
		if fileExists(makepath(dstDir, serverDirName, "Default-568h@2x.png")) then
			zipExtra = " -x '"..serverDirName.."/Default-568h@2x.png'"
		end

		-- We use the '-V' option to unzip to stop it stripping semi-colons from the end of filenames
		local result, errMsg = runScript( "unzip -q -V -o "..tmpDir.."/output.zip -d "..quoteString( dstDir )..zipExtra )

		if result ~= 0 then
			return "ERROR: unzipping output.zip failed: "..tostring(errMsg)
		end

		-- Rename the "resource.car" file to "resource.corona-archive" because Apple chokes on random ".car" files
		runScript( "mv -f "..quoteString(makepath(dstDir, serverDirName, "resource.car")).." ".. quoteString(makepath(dstDir, serverDirName, "resource.corona-archive")) )

		-- If the server's app name differs from ours, use ours
		if serverAppName ~= options.dstFile then

			-- The ".build" directory will exist if this is a plugin build (which will create the executable later)
			if not fileExists(makepath(dstDir, serverDirName, ".build")) then
				-- Rename the executable in the bundle
				runScript( "mv -f "..quoteString(makepath(dstDir, serverDirName, serverAppName)).." ".. quoteString(makepath(dstDir, serverDirName, options.dstFile)))
			end

			-- Rename the bundle itself
			runScript( "rm -rf ".. options.appBundleFile ) -- remove any old bundle
			runScript( "mv -f "..quoteString(makepath(dstDir, serverDirName)).." ".. options.appBundleFile )
		end

		result = platformSupport.compileLegacyAssets(options, platformSupportContext())
		if result then
			return result
		end

		-- Integrate platform-specific native and Lua plugins.
		result = buildExe( options )

		if result then
			return result
		end

		-- Compile a project-provided Xcode asset catalog.
		local platformSettings = getPlatformSettings(options)
		if platformSettings then
			setStatus("Compiling Xcode assets catalog")
			local xcassetPlatformOptions = {}
			for _, targetDeviceName in ipairs(platformConfig.targetDevices) do
				table.insert(xcassetPlatformOptions, { "target-device", targetDeviceName })
			end
			table.insert(xcassetPlatformOptions, { "minimum-deployment-target", platformConfig.minimumDeploymentTarget })
			table.insert(xcassetPlatformOptions, { "platform", isSimulatorBuild(options) and platformConfig.simulatorSDK or platformConfig.deviceSDK })
			table.insert(xcassetPlatformOptions, { "app-icon", platformConfig.appIcon })
			if platformConfig.launchImage then
				table.insert(xcassetPlatformOptions, { "launch-image", platformConfig.launchImage })
			end
			err = CoronaPListSupport.compileXcassets(options, tmpDir, srcAssets, xcassetPlatformOptions, platformSettings)
			if err then
				return err
			end
		end

		setStatus("Packaging app")
		-- We get the signingIdentity as a cert fingerprint but we also need the plaintext name
		if options.signingIdentity then
			options.signingIdentityName = captureCommandOutput("security find-identity -p codesigning | grep '".. options.signingIdentity .."' | sed -e 's/.*\\(\".*\"\\).*/\\1/'")
			if not options.signingIdentityName or options.signingIdentityName == "" then
				print("WARNING: identity '"..options.signingIdentity.."' does not appear to be valid for codesigning.  You should open Keychain Access and verify that your signing identities are valid")
			else
				print("Code signing identity: ".. options.signingIdentityName .." (".. options.signingIdentity ..")")
			end
		end

		print("====================================")
		print("AppleMobilePostPackage: options: "..json.prettify(options))
		print("====================================")

		-- finalize package
		result = generateFiles( options )

		if result then
			return result
		end


		result = packageApp( options )
		
		if result then
			return result
		end

	end

	return err
end
