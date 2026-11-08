"""Sphinx configuration for K8s 学习手册 (Read the Docs theme, Cloudflare Pages)."""

from datetime import date

project = "K8s 学习手册"
author = "Jas0n0ss"
copyright = f"{date.today().year}, Jas0n0ss"

version = "1.2"
release = "1.2.0"

language = "zh_CN"
root_doc = "index"
source_suffix = {".md": "markdown"}
templates_path = ["_templates"]
exclude_patterns = ["_build", "Thumbs.db", ".DS_Store"]

extensions = [
    "myst_parser",
    "sphinx_rtd_theme",
    "sphinxcontrib.mermaid",
]

myst_enable_extensions = [
    "colon_fence",
    "deflist",
    "fieldlist",
    "tasklist",
    "attrs_inline",
    "attrs_block",
    "substitution",
]
myst_heading_anchors = 3
myst_links_external_new_tab = False
myst_all_links_external = True
myst_fence_as_directive = ["mermaid"]

html_theme = "sphinx_rtd_theme"
html_theme_options = {
    "collapse_navigation": True,
    "sticky_navigation": True,
    "navigation_depth": 4,
    "includehidden": True,
    "titles_only": True,
    "prev_next_buttons_location": "bottom",
    "style_external_links": False,
}

html_favicon = "_static/favicon.svg"
html_static_path = ["_static"]
html_css_files = ["custom.css"]
html_js_files = ["theme-toggle-v2.js"]
html_extra_path = ["_extra"]
html_link_suffix = ""

html_search_language = "zh"
html_search_options = {"type": "default"}
html_show_sourcelink = True
sourcelink_suffix = ".md"
html_show_sphinx = False
html_show_copyright = True
html_last_updated_fmt = "%Y-%m-%d"

html_context = {
    "display_github": True,
    "github_user": "Jas0n0ss",
    "github_repo": "k8s-handbook",
    "github_version": "main",
    "conf_py_path": "/docs/",
}

mermaid_output_format = "raw"
mermaid_use_local = "mermaid/mermaid.esm.min.mjs"
mermaid_init_config = {"startOnLoad": False, "htmlLabels": False, "flowchart": {"htmlLabels": False}}
mermaid_dark_theme = "default"
mermaid_width = "100%"
mermaid_height = "auto"

suppress_warnings = ["myst.header", "myst.xref_missing"]
