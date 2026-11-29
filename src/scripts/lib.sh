#
# Common helper functions
#

PRIMARY_URL="${PRIMARY_URL:-http://archive.ubuntu.com/ubuntu}"
PORTS_URL="${PORTS_URL:-http://ports.ubuntu.com/ubuntu-ports/ubuntu-ports}"

# Returns the HTTP status code for a URL without downloading the body.
# $1: URL to check
function get_url_http_status() {
  local url="${1}"
  curl --head --silent --output /dev/null --write-out "%{http_code}" "$url"
}

# Determine if we can use the primary mirror or need to use the "old-releases" mirror.
# Because every 6 months (for non-LTS releases) [1], the releases are moved from the primary
# mirror to the old-releases mirror. To keep the build working we must use the
# old-releases mirror when this happens.
#
# The intent is not to create new releases based on end-of-life versions, but to be able to
# add releases without immediately deprecating old ones.
#
# [1] https://endoflife.date/ubuntu
#
# Sets the URL variable in the calling scope.
# Reads CODENAME and ARCH variables from the calling scope.
function identify_sources_url_old_release_or_port() {
  if [ "$CODENAME" = "INVALID" ] || [ "$ARCH" = "INVALID" ]; then
    echo "The variable CODENAME=${CODENAME} or ARCH=${ARCH} was not set correctly. Are you using the Makefile? Please consult build instructions."
    exit 1
  elif [ "$ARCH" = "amd64" ] || [ "$ARCH" = "i386" ]; then
    echo "Setting URL to main mirror"
    URL="$PRIMARY_URL"
  else
    echo "Setting URL to ports mirror"
    URL="$PORTS_URL"
  fi

  # The file named "Release" on the remote server is small, and sufficient to determine if the path is valid
  local release_file_path="dists/$CODENAME/Release"
  local http_status
  # Try the primary mirror first
  http_status=$(get_url_http_status "$URL/$release_file_path")
  echo "HTTP status for $URL/$release_file_path: $http_status"
  if [ "$http_status" = "404" ]; then
    # If the primary mirror 404'd, try the old-releases mirror
    local old_releases_url="https://old-releases.ubuntu.com/ubuntu"
    echo "URL returned 404. Trying old-releases mirror: $old_releases_url/$release_file_path"
    http_status=$(get_url_http_status "$old_releases_url/$release_file_path")
    echo "HTTP status for $old_releases_url/$release_file_path: $http_status"
    # Hopefully at least the old-releases mirror succeeded!
    if [ "$http_status" != "200" ]; then
      echo "Error: old-releases mirror returned HTTP $http_status for $CODENAME. Cannot determine apt sources URL."
      exit 1
    fi
    echo "Setting URL to old-releases mirror"
    URL="$old_releases_url"
  fi
}

# Check dependency exists
#
# $1: command to test
#
function exit_if_missing_command() {
    COMMAND="${1}"
    if ! command -v $COMMAND 2>&1 >/dev/null
    then
       echo "Missing command ${COMMAND}. Please confirm it's installed. Exiting."
       exit 1
    fi
}


# Creates an Ubuntu root filesystem (debootstrap first and second stage) in the given directory, using the debootstrap
# package cache (downloading it into the cache first if not yet cached).
#
# $1: Directory to create the root filesystem in (must exist)
#
# Reads CODENAME, ARCH, URL, PKG_CACHE_DIRECTORY, DEBOOTSTRAP_CACHE_DIRECTORY and DEBOOTSTRAP_SCRIPT_DIRECTORY from the
# calling scope. Exits the script on failure.
function debootstrap_rootfs() {
    local target="${1}"
    # For end-of-life Ubuntu releases, we need to specify the paths to the GPG keys manually.
    #
    # Specifically:
    # * Ubuntu 18.04 (Bionic) uses Ubuntu Archive Automatic Signing Key (2012)
    # * Ubuntu 20.04 (Focal), 24.10 (Oracular) uses Ubuntu Archive Automatic Signing Key (2018) 
    #
    # The public keys to verify the GPG signatures of the Ubuntu DEB packages appear rotated every 6 or so years,
    # The build host machine (eg, Docker container)'s "ubuntu-keyring" package provides these GPG public keys, and the
    # "debootstrap" (eg, src/third-party/debootstrap submodule) references these paths.
    # Unfortunately since these two packages come from different sources (debootstrap is the latest upstream),
    # the paths aren't guaranteed to be aligned, so we specify them manually for now
    #
    # Useful commands :
    # * List all ubuntu GPG keys paths within the keyring package: dpkg -L ubuntu-keyring 
    # * List the keys within the keyring: gpg --show-keys /usr/share/keyrings/ubuntu-archive-keyring.gpg
    #
    # Upstream debootstrap picks ubuntu-archive-removed-keys.gpg as soon as a release is end-of-life (per distro-info),
    # even while archive.ubuntu.com still serves it signed with the current key. That broke the build of each release
    # on its end-of-life date (Bionic, Focal, Oracular, then Questing), so always use the current archive keyring.
    KEYRING_OPTS="--keyring=/usr/share/keyrings/ubuntu-archive-keyring.gpg"

    # debootstrap part 1/2: If package cache doesn't exist, download the packages
    # used in a base Debian system into the package cache directory [1]
    #
    # [1] https://unix.stackexchange.com/a/397966
    if [ ! -d "$PKG_CACHE_DIRECTORY/$DEBOOTSTRAP_CACHE_DIRECTORY" ] ; then
        mkdir -p $PKG_CACHE_DIRECTORY/$DEBOOTSTRAP_CACHE_DIRECTORY
        # Selecting a geographically closer APT mirror may increase network transfer rates.
        #
        # Note: After the support window for a specific release ends, the packages are moved to the 'old-releases' 
        # URL [1], which means substitution becomes mandatory in-order to build older releases from scratch.
        #
        # [1] http://old-releases.ubuntu.com/ubuntu
        TARGET_FOLDER=`readlink -f $PKG_CACHE_DIRECTORY/$DEBOOTSTRAP_CACHE_DIRECTORY`
        # For Ubuntu 25.10 (Questing), 26.04 (Resolute) and 26.10 (Stonking), exclude Rust coreutils and include GNU coreutils
        # to work around package dependency issues (TODO: add issue reference)
        if [ "$CODENAME" == "questing" ] || [ "$CODENAME" == "resolute" ] || [ "$CODENAME" == "stonking" ]; then
            EXCLUDE_PACKAGES_OPTS="--exclude=coreutils-from-uutils,rust-coreutils"
            INCLUDE_PACKAGES_OPTS="--include=coreutils-from-gnu,gnu-coreutils"
            NO_RESOLVE_DEPS_OPT="--no-resolve-deps"
            # With --no-resolve-deps, only Priority required/important packages are fetched. On 26.10 (Stonking), apt
            # depends on 'sqv', and networkd-dispatcher/libpam-systemd/systemd-resolved depend on
            # 'default-dbus-system-bus | dbus-system-bus' (provided by 'dbus-broker'), all of which are Priority optional.
            if [ "$CODENAME" == "stonking" ]; then
                INCLUDE_PACKAGES_OPTS="$INCLUDE_PACKAGES_OPTS,sqv,dbus-broker"
            fi
        else
            EXCLUDE_PACKAGES_OPTS=""
            INCLUDE_PACKAGES_OPTS=""
            NO_RESOLVE_DEPS_OPT=""
        fi
        pushd ${DEBOOTSTRAP_SCRIPT_DIRECTORY}
        DEBOOTSTRAP_DIR=${DEBOOTSTRAP_SCRIPT_DIRECTORY} ./debootstrap \
            ${KEYRING_OPTS} \
            --arch=$ARCH \
            ${EXCLUDE_PACKAGES_OPTS} \
            ${INCLUDE_PACKAGES_OPTS} \
            ${NO_RESOLVE_DEPS_OPT} \
            --foreign \
            $CODENAME \
            $TARGET_FOLDER \
            "$URL"
        RET=$?
        popd
        if [[ $RET -ne 0 ]]; then
            echo "debootstrap part 1/2 failed. This may occur if you're using an older version of deboostrap"
            echo "that doesn't have a script for \"$CODENAME\". Please consult the build instructions." 
            exit 1
        fi
    fi

    echo "Copy debootstrap package cache"
    rsync --archive "$PKG_CACHE_DIRECTORY/$DEBOOTSTRAP_CACHE_DIRECTORY/" "$target/"
    RET=$?
    if [[ $RET -ne 0 ]]; then
        echo "Failed to copy"
        exit 1
    fi

    # For Ubuntu 25.10 (Questing), 26.04 (Resolute) and 26.10 (Stonking) the GNU coreutils binaries are shipped as
    # /usr/bin/gnucat, /usr/bin/gnuls etc, with the unprefixed names (/usr/bin/cat etc) being symlinks that are only
    # provided by the 'coreutils-from-gnu' package. That package is not part of debootstrap's first-stage extraction,
    # but the second-stage debootstrap script needs 'cat' before it can unpack anything. Extract the (symlink-only)
    # package up-front so that 'cat' exists. The package is installed properly by dpkg during the second stage.
    if [ "$CODENAME" == "questing" ] || [ "$CODENAME" == "resolute" ] || [ "$CODENAME" == "stonking" ]; then
        for deb in "$target"/var/cache/apt/archives/coreutils-from-gnu_*.deb; do
            dpkg-deb --extract "$deb" "$target/"
        done
    fi

    # debootstrap part 2/2: Bootstrap a Debian root filesystem based on cached packages directory (part 2/2)
    chroot "$target"/ /bin/bash -c "DEBOOTSTRAP_DIR=\"debootstrap\" ./debootstrap/debootstrap --second-stage"
    RET=$?
    if [[ $RET -ne 0 ]]; then
        echo "debootstrap part 2/2 failed. This may occur if the package cache ($PKG_CACHE_DIRECTORY/$DEBOOTSTRAP_CACHE_DIRECTORY/)"
        echo "exists but is not fully populated. If so, deleting this directory might help. Please consult the build instructions." 
        exit 1
    fi
}
