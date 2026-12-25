<!--
Copyright (c) 2026 Roland T. Lichti
SPDX-License-Identifier: Apache-2.0
-->
# Contributing to the Microservice Helm Chart

You want to contribute to the microservice Helm chart? Welcome! Please read this document to understand what you can do:
 * [Help Others](#help-others)
 * [Analyze Issues](#analyze-issues)
 * [Report an Issue](#report-an-issue)
 * [Contribute Code](#contribute-code)

## Help Others

You can help the microservice Helm chart project by helping others who use it and need support.

## Analyze Issues

Analyzing issue reports can be a lot of effort. Any help is welcome!
Go to [the GitHub issue tracker](https://github.com/KaiserpfalzEDV/helm-microservice/issues?state=open) and find an open issue which needs additional work or a bugfix (e.g. issues labeled with "help wanted" or "bug").

Additional work could include any further information, or a gist, or it might be a hint that helps understanding the issue. Maybe you can even find and [contribute](#contribute-code) a bugfix?

## Report an Issue

If you find a bug - behaviour of the chart contradicting your expectation - you are welcome to report it.
We can only handle well-reported, actual bugs, so please follow the guidelines below.

Once you have familiarized with the guidelines, you can go to the [GitHub issue tracker of the microservice Helm chart](https://github.com/KaiserpfalzEDV/helm-microservice/issues/new) to report the issue.

### Quick Checklist for Bug Reports

Issue report checklist:
 * Real, current bug
 * No duplicate
 * Reproducible
 * Good summary
 * Well-documented
 * Minimal example
 * Use the bug issue type and fill the template


### Issue handling process

When an issue is reported, a committer will look at it and either confirm it as a real issue, close it if it is not an issue, or ask for more details.

An issue that is about a real bug is closed as soon as the fix is committed.


### Reporting Security Issues

If you find a security issue, please act responsibly and report it not in the public issue tracker, but directly to us, so we can fix it before it can be exploited.
Please send the related information to [Kaiserpfalz EDV-Service Support](mailto:support@kaiserpfalz-edv.de) using [PGP for e-mail encryption](https://global.sap.com/pc/security/keyblock.txt).
If we don't react within 2 business days, we accept public reporting without complaining about it.

### Usage of Labels

GitHub offers labels to categorize issues. We defined the following labels so far:

Labels for issue categories:
 * bug: this issue is a bug in the code
 * enhancement: this issue is a request for a new functionality or an enhancement request

Status of open issues:
 * help wanted: the feature request is approved and you are invited to contribute

Status/resolution of closed issues:
 * wontfix: while acknowledged to be an issue, a fix cannot or will not be provided

The labels can only be set and modified by committers.


### Issue Reporting Disclaimer

We want to improve the quality of the microservice Helm chart and good bug reports are welcome! But our capacity is limited, thus we reserve the right to close or to not process insufficient bug reports in favor of those which are very cleanly documented and easy to reproduce. Even though we would like to solve each well-documented issue, there is always the chance that it will not happen - remember: the microservice Helm chart is Open Source and comes without warranty.

Bug report analysis support is very welcome! (e.g. pre-analysis or proposing solutions)


## Contribute Code

You are welcome to contribute code to the microservice Helm chart in order to fix bugs or to implement new features.

There are three important things to know:

1.  You must be aware of the Apache License 2.0 (which describes contributions) and **agree to the Contributors License Agreement**. This is common practice in all major Open Source projects.
 For company contributors special rules apply. See the respective section below for details.
2.  There are **several requirements regarding code style, quality, and product standards** which need to be met (we also have to follow them). The respective section below gives more details on the coding guidelines.
3.  **Not all proposed contributions can be accepted**. Some features may e.g. just fit a third-party add-on better. The code must fit the overall direction of the microservice Helm chart and really improve it. The more effort you invest, the better you should clarify in advance whether the contribution fits: the best way would be to just open an issue to discuss the feature you plan to implement (make it clear you intend to contribute).

### Contributor License Agreement

When you contribute (code, documentation, or anything else), you have to be aware that your contribution is covered by the
same [Apache License 2.0](LICENSE) that is applied to the chart itself.
In particular you need to agree to the Individual Contributor License Agreement,
which can be [found here](https://gist.github.com/klenkes74/b76f623edb7830b4344ef2d5e373075e).
(This applies to all contributors, including those contributing on behalf of a company). If you agree to its content, you 
simply have to use the sign-off function of git as during the commit.

#### Company Contributors

If employees of a company contribute code, in **addition** to the individual agreement above, there needs to be one company 
agreement submitted. This is mainly for the protection of the contributing employees.

A company representative authorized to do so needs to download, fill, and print the
[Corporate Contributor License Agreement](KES%20Corporate%20Contributor%20License%20Agreement%20(2019-12-31).pdf)
form. Then either:

- Scan it and e-mail it to [support@kaiserpfalz-edv.de](mailto:support@kaiserpfalz-edv.de)
- Send it by traditional letter to: *Kaiserpfalz EDV-Service, Roland T. Lichti, Darmstädter Str. 12, 64625 Bensheim, 
  GERMANY*


### Contribution Content Guidelines

These are some of the rules we try to follow:

- Follow the rules in [`docs/CLAUDE.md`](docs/CLAUDE.md); they apply to people and AI agents alike.
- Put the templates of an option into `templates/option.<name>.yaml` and its named templates into
  `templates/_<name>.tpl`; keep shared definitions in `templates/_helpers.tpl`.
- Use two spaces for indentation in YAML and templates.
- Comment every named template and every non-obvious block.
- Add or change the rendering check `helm/tests/render-<name>.sh` for every change, and run all checks and
  `helm lint helm` before you open a pull request.
- Document every value in `helm/values.yaml` and in the user documentation below `docs/modules/ROOT`.
- Mark incompatible changes with `!` in the commit message and describe the upgrade in the user documentation.

### Releases

release-please releases the chart from the Conventional Commits on `main`. `fix` raises the patch version, `feat` the
minor version, and `!` or a `BREAKING CHANGE:` footer the major version. Merging the release pull request creates the
tag `v<version>` and publishes the chart to `oci://quay.io/kaiserpfalzedv/helm/microservice`. Do not change the
version in `Chart.yaml` or the changelog by hand.

### How to contribute - the Process

1. Make sure the change would be welcome (e.g. a bugfix or a useful feature); best do so by proposing it in a GitHub
   issue.
2. Fork the repository, create a branch, and do your change.
3. Commit with sign-off (`git commit -s`) and push your changes on that branch.
4. In the commit message (Conventional Commits):
   - Describe the problem you fix with this change.
   - Describe the effect that this change has from a user's point of view.
   - Describe the technical details of what you changed.
5. If your change fixes an issue reported at GitHub, add the line `Fixes #(issueNumber)` to the commit message (no
   colon after "Fixes").
6. Create a pull request.
7. Wait for our code review and approval, possibly enhancing your change on request.
8. Once the change has been approved, we merge it; feel free to delete the now obsolete branch.
