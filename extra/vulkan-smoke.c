/*
 * Creates a Vulkan instance through the packaged loader and driver and prints
 * every physical device it enumerates. Used to check that the drop is complete.
 *
 *   cc -o /tmp/vulkan-smoke extra/vulkan-smoke.c \
 *      -I install/arm64/include -L drop/lib -lvulkan \
 *      -Wl,-rpath,"$(pwd)/drop/lib"
 *   VK_DRIVER_FILES="$(pwd)/drop/vulkan/icd.d/kosmickrisp_mesa_icd.aarch64.json" \
 *      /tmp/vulkan-smoke
 */
#include <stdio.h>
#include <stdlib.h>
#include <vulkan/vulkan.h>

int main(void) {
    VkApplicationInfo app = {
        .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
        .pApplicationName = "vulkan-smoke",
        .apiVersion = VK_API_VERSION_1_4,
    };
    VkInstanceCreateInfo create = {
        .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
        .pApplicationInfo = &app,
    };
    VkInstance instance;
    if (vkCreateInstance(&create, NULL, &instance) != VK_SUCCESS) {
        fprintf(stderr, "vkCreateInstance failed\n");
        return 1;
    }

    uint32_t count = 0;
    vkEnumeratePhysicalDevices(instance, &count, NULL);
    VkPhysicalDevice *devices = calloc(count + 1, sizeof(*devices));
    vkEnumeratePhysicalDevices(instance, &count, devices);

    for (uint32_t i = 0; i < count; i++) {
        VkPhysicalDeviceProperties2 props = {
            .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2,
        };
        VkPhysicalDeviceDriverProperties driver = {
            .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES,
        };
        props.pNext = &driver;
        vkGetPhysicalDeviceProperties2(devices[i], &props);
        printf("device: %s\ndriver: %s\napi:    %u.%u.%u\n",
               props.properties.deviceName, driver.driverName,
               VK_VERSION_MAJOR(props.properties.apiVersion),
               VK_VERSION_MINOR(props.properties.apiVersion),
               VK_VERSION_PATCH(props.properties.apiVersion));
    }

    vkDestroyInstance(instance, NULL);
    free(devices);
    if (count == 0) {
        fprintf(stderr, "no physical devices\n");
        return 1;
    }
    return 0;
}
