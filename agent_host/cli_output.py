"""Coloured CLI status lines for the backend entry point (main.py)."""

from __future__ import annotations

import sys


def print_error(message: str, no_color: bool = False) -> None:
    """Print an error message to stderr.
    
    Args:
        message: Error message to print.
        no_color: If True, don't use ANSI colors.
    """
    if no_color:
        print(f"Error: {message}", file=sys.stderr)
    else:
        print(f"\033[91mError:\033[0m {message}", file=sys.stderr)


def print_success(message: str, no_color: bool = False) -> None:
    """Print a success message to stdout.
    
    Args:
        message: Success message to print.
        no_color: If True, don't use ANSI colors.
    """
    if no_color:
        print(f"Success: {message}")
    else:
        print(f"\033[92mSuccess:\033[0m {message}")


def print_info(message: str, no_color: bool = False) -> None:
    """Print an info message to stdout.
    
    Args:
        message: Info message to print.
        no_color: If True, don't use ANSI colors.
    """
    if no_color:
        print(f"Info: {message}")
    else:
        print(f"\033[94mInfo:\033[0m {message}")
