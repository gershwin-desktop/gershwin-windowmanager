# __GENERATED__ makefile marker
#

include $(GNUSTEP_MAKEFILES)/common.make
-include ../GNUmakefile.super

GNUSTEP_OBJ_DIR=./obj

TEST_TOOL_NAME =  refusedclose closedialog overviewwhileswitching keymapchange listchanges ownwindows keymapgrabs

ADDITIONAL_CPPFLAGS += -I$(GNUSTEP_MAKEFILES)/TestFramework

ifeq ($(gcov),yes)
ADDITIONAL_OBJCFLAGS += -ftest-coverage -fprofile-arcs
ADDITIONAL_OBJCCFLAGS += -ftest-coverage -fprofile-arcs
ADDITIONAL_LDFLAGS += -ftest-coverage -fprofile-arcs
ADDITIONAL_TOOL_LIBS+=-lgcov
endif

ADDITIONAL_OBJCFLAGS += -Wno-deprecated
ADDITIONAL_OBJCCFLAGS += -Wno-deprecated


refusedclose_OBJC_FILES=refusedclose.m
closedialog_OBJC_FILES=closedialog.m
overviewwhileswitching_OBJC_FILES=overviewwhileswitching.m
keymapchange_OBJC_FILES=keymapchange.m
keymapgrabs_OBJC_FILES=keymapgrabs.m
listchanges_OBJC_FILES=listchanges.m
ownwindows_OBJC_FILES=ownwindows.m

-include GNUmakefile.preamble
-include make-check.mak
include $(GNUSTEP_MAKEFILES)/test-tool.make
-include GNUmakefile.postamble

after-clean::
	rm -f core core.* *.core \
	test_*.out test_*.err \
	tests.log tests.sum oldtests.log oldtests.sum
