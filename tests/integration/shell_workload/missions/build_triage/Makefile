all:
	@"$(PYTHON)" noise.py before
	@cc -fno-color-diagnostics -c broken.c; status=$$?; "$(PYTHON)" noise.py after; exit $$status
