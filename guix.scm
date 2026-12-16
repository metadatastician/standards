;; SPDX-License-Identifier: MPL-2.0
;; Build the canon source package with guix build -f guix.scm.
;; Use guix shell -D -f guix.scm for the development environment.

(use-modules (guix packages)
             (guix gexp)
             (guix git-download)
             (guix build-system copy)
             (guix licenses)
             (gnu packages base)
             (gnu packages bash))

(define checkout (dirname (current-filename)))

(package
  (name "standards")
  (version "0.1.0")
  (source (local-file checkout "standards-checkout"
                      #:recursive? #t
                      #:select? (git-predicate checkout)))
  (build-system copy-build-system)
  (arguments
   (list #:install-plan
         #~'(("canon.lock" "share/standards/")
             ("0-canon" "share/standards/0-canon")
             (".machine_readable/template-capability-gates.toml"
              "share/standards/.machine_readable/"))))
  (inputs (list coreutils bash))
  (synopsis "Hyperpolymath canon and its locked artefacts")
  (description "Installs canon.lock with the criteria, gates, governance
and lifecycle sources at the paths used by the lock.")
  (home-page "https://github.com/metadatastician/standards")
  (license mpl2.0))
