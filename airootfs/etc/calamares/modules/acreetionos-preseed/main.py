"""AcreetionOS Server — unattended preseed.

The desktop profile asks for username, full name and locale on the users and
locale pages. Those pages are view modules: they fill Calamares' global
storage when the user clicks Next, and the job modules in the exec sequence
read it from there. There is no page here, so this module writes the same
keys the stock modules (localecfg, networkcfg, displaymanager) expect.

Deliberately does not set autoLoginUser: displaymanager reads that key to
decide whether to turn on autologin, and autologin has no business being on
a server.
"""

import os
import shutil

import libcalamares


def pretty_name():
    return "Preseeding the install answers."


def run():
    conf = libcalamares.job.configuration
    gs = libcalamares.globalstorage

    username = conf.get("username", "admin")
    locale = conf.get("locale", "en_US.UTF-8")

    gs.insert("username", username)
    gs.insert("fullName", conf.get("fullName", "AcreetionOS Admin"))

    # localecfg (stock module) reads this map, enables the locale in
    # /etc/locale.gen, runs locale-gen and writes /etc/locale.conf. Give it
    # every LC_* key so the result is identical to clicking through the
    # desktop locale page.
    gs.insert("localeConf", {
        "LANG": locale,
        "LC_NUMERIC": locale,
        "LC_TIME": locale,
        "LC_MONETARY": locale,
        "LC_PAPER": locale,
        "LC_NAME": locale,
        "LC_ADDRESS": locale,
        "LC_TELEPHONE": locale,
        "LC_MEASUREMENT": locale,
        "LC_IDENTIFICATION": locale,
    })

    # Credentials: the launcher generates them per install at runtime —
    # nothing hardcoded, same as the old installer's openssl rand. Unpackfs
    # has already put the target rootfs in place, so stage the file where the
    # chroot config script can read it. acreetionos-server-config removes it
    # again, so it never ends up on the installed system: it only exists
    # between here and the end of that script.
    answers = conf.get("answersFile", "/run/acreetionos-auto/answers.env")
    root = gs.value("rootMountPoint")
    if not root:
        return ("Preseed failed", "rootMountPoint is empty - run this after mount/unpackfs")
    if not os.path.isfile(answers):
        return ("Preseed failed", "missing generated answers file: %s" % answers)

    target = os.path.join(root, "root", ".acreetionos-answers.env")
    try:
        shutil.copyfile(answers, target)
        os.chmod(target, 0o600)
    except OSError as e:
        return ("Preseed failed", "could not stage credentials: %s" % e)

    libcalamares.utils.debug(
        "preseed: username=%s locale=%s answers=%s" % (username, locale, answers)
    )
    return None
