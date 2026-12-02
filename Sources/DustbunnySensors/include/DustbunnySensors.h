#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Temperature sensors (°C) by sensor name, read from the IOHID event system.
/// Works on Apple silicon; returns an empty dictionary where no sensors are exposed.
NSDictionary<NSString *, NSNumber *> *DBReadTemperatures(void);

NS_ASSUME_NONNULL_END
