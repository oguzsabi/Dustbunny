#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Temperature sensors (°C) by sensor name, read from the IOHID event system.
/// Works on Apple silicon; returns an empty dictionary where no sensors are exposed.
NSDictionary<NSString *, NSNumber *> *DBReadTemperatures(void);

/// The hottest processor core in °C, as the Mac's own controller reports it, or NAN where it doesn't.
/// Exactly 40 can stand for sleeping cores; see `MonitorMath.cpuHeat`.
double DBReadCPUTemperature(void);

NS_ASSUME_NONNULL_END
