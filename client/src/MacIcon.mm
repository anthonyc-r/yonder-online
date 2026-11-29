#include "MacIcon.h"
#include "Paths.h"

#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>

#include <string>

namespace yonder {

void applyAppIcon() {
    @autoreleasepool {
        NSImage *image = nil;

        const std::string res = bundleResourceDir();
        const std::string icns = res.empty() ? std::string() : res + "/Yonder.icns";
        const std::string png = iconFile();

        auto load = [](const std::string& path) -> NSImage * {
            if (path.empty())
                return nil;
            NSString *ns = [NSString stringWithUTF8String:path.c_str()];
            if (!ns)
                return nil;
            return [[NSImage alloc] initWithContentsOfFile:ns];
        };

        image = load(icns);
        if (!image)
            image = load(png);
        if (!image)
            image = [NSImage imageNamed:@"Yonder"];
        if (!image)
            return;

        if (NSApp)
            [NSApp setApplicationIconImage:image];
    }
}

} // namespace yonder
