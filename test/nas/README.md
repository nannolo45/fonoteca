`test/nas_test.dart` is skipped unless a server is available. To run it, share one folder
over SMB and/or WebDAV and set:

    TEST_SHARED_DIR   the local path of the shared folder
    TEST_SMB_HOST     for example 127.0.0.1:1445 (share name in TEST_SMB_SHARE, default "music")
    TEST_DAV_URL      for example http://127.0.0.1:8099/
    TEST_USER, TEST_PASSWORD
