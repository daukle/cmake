include(FetchContent)
FetchContent_Declare(dep URL "${archive}" URL_HASH SHA256=${digest} DOWNLOAD_EXTRACT_TIMESTAMP ON)
FetchContent_MakeAvailable(dep)
