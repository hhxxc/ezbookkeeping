<template>
    <f7-page>
        <f7-navbar :title="tt('Settings')" :back-link="tt('Back')"></f7-navbar>

        <f7-block-title class="margin-top">{{ currentNickName }}</f7-block-title>
        <f7-list strong inset dividers>
            <f7-list-item :title="tt('User Profile')" link="/user/profile"></f7-list-item>
            <f7-list-item :title="tt('Transaction Categories')" link="/category/all"></f7-list-item>
            <f7-list-item :title="tt('Transaction Tags')" link="/tag/list"></f7-list-item>
            <f7-list-item :title="tt('Transaction Templates')" link="/template/list"></f7-list-item>
            <f7-list-item :title="tt('Scheduled Transactions')" link="/schedule/list" v-if="isUserScheduledTransactionEnabled()"></f7-list-item>
            <f7-list-item :title="tt('Data Management')" link="/user/data/management"></f7-list-item>
            <f7-list-item :title="tt('Two-Factor Authentication')" link="/user/2fa"></f7-list-item>
            <f7-list-item :title="tt('Device & Sessions')" link="/user/sessions"></f7-list-item>
            <f7-list-item :title="tt('Wake on LAN')" :after="wakeOnLanSending ? tt('Sending...') : ''" @click="wakeOnLanComputer"></f7-list-item>
            <f7-list-button :class="{ 'disabled': logouting }" @click="logout">{{ tt('Log Out') }}</f7-list-button>
        </f7-list>

        <f7-block-title>{{ tt('Application') }}</f7-block-title>
        <f7-list strong inset dividers class="settings-list">
            <f7-list-item
                link="#"
                :title="tt('Theme')"
                :after="findNameByValue(allThemes, currentTheme)"
                @click="showThemePopup = true"
            >
                <list-item-selection-popup value-type="item"
                                           key-field="value" value-field="value"
                                           title-field="name"
                                           :title="tt('Theme')"
                                           :enable-filter="true"
                                           :filter-placeholder="tt('Theme')"
                                           :filter-no-items-text="tt('No results')"
                                           :items="allThemes"
                                           v-model:show="showThemePopup"
                                           v-model="currentTheme">
                </list-item-selection-popup>
            </f7-list-item>

            <f7-list-item :title="tt('Text Size')" link="/settings/textsize"></f7-list-item>

            <f7-list-item
                class="item-truncate-after-text"
                link="#"
                @click="showTimezonePopup = true"
            >
                <template #after-title>
                    <div class="item-actual-title">
                        <span>{{ tt('Timezone') }}</span>
                    </div>
                </template>
                <template #after>
                    {{ currentTimezoneName }}
                </template>
                <list-item-selection-popup value-type="item"
                                           key-field="name" value-field="name"
                                           title-field="displayNameWithUtcOffset"
                                           :title="tt('Timezone')"
                                           :enable-filter="true"
                                           :filter-placeholder="tt('Timezone')"
                                           :filter-no-items-text="tt('No results')"
                                           :items="allTimezones"
                                           v-model:show="showTimezonePopup"
                                           v-model="timeZone">
                </list-item-selection-popup>
            </f7-list-item>

            <f7-list-item :title="tt('Application Lock')" :after="isEnableApplicationLock ? tt('Enabled') : tt('Disabled')" link="/app_lock"></f7-list-item>

            <f7-list-item :title="tt('Exchange Rates Data')" :after="exchangeRatesLastUpdateDate" link="/exchange_rates"></f7-list-item>

            <f7-list-item>
                <template #after-title>
                    {{ tt('Auto-update Exchange Rates Data') }}
                </template>
                <template #after>
                    <f7-toggle v-model:checked="isAutoUpdateExchangeRatesData"></f7-toggle>
                </template>
            </f7-list-item>

            <f7-list-item>
                <template #after-title>
                    {{ tt('Show Account Balance') }}
                </template>
                <template #after>
                    <f7-toggle v-model:checked="showAccountBalance"></f7-toggle>
                </template>
            </f7-list-item>

            <f7-list-item :title="tt('Page Settings')" link="/settings/page"></f7-list-item>
            <f7-list-item :title="tt('Statistics Settings')" link="/statistic/settings"></f7-list-item>
            <f7-list-item :title="tt('Settings Sync')" link="/settings/sync"></f7-list-item>

            <f7-list-item>
                <template #after-title>
                    {{ tt('Enable Swipe Back') }}
                </template>
                <template #after>
                    <f7-toggle v-model:checked="isEnableSwipeBack"></f7-toggle>
                </template>
            </f7-list-item>

            <f7-list-item>
                <template #after-title>
                    {{ tt('Enable Animation') }}
                </template>
                <template #after>
                    <f7-toggle v-model:checked="isEnableAnimate"></f7-toggle>
                </template>
            </f7-list-item>

            <f7-list-item :title="tt('Browser Cache Management')" link="/settings/browser_caches"></f7-list-item>
            <f7-list-item link="#" no-chevron :title="tt('Switch to Desktop Version')" @click="switchToDesktopVersion"></f7-list-item>

            <f7-list-item :title="tt('About')" link="/about" :after="version"></f7-list-item>

            <f7-list-item>
                <template #after-title>
                    <span>{{ tt('Home Background Image') }}</span>
                </template>
                <template #after>
                    <div class="display-flex align-items-center">
                        <img v-if="homeBackgroundImage" :src="services.getHomeBackgroundImageUrl(homeBackgroundImage)" style="width: 40px; height: 20px; object-fit: cover; margin-right: 8px; border-radius: 4px;" />
                        <f7-link @click="onHomeBackgroundImageClick">{{ homeBackgroundImage ? tt('Change') : tt('Upload') }}</f7-link>
                        <f7-link v-if="homeBackgroundImage" @click="onRemoveHomeBackgroundImage" class="margin-inline-start-half">{{ tt('Remove') }}</f7-link>
                    </div>
                </template>
            </f7-list-item>

            <f7-list-item>
                <template #after-title>
                    <span>{{ tt('Page Background Image') }}</span>
                </template>
                <template #after>
                    <div class="display-flex align-items-center">
                        <img v-if="pageBackgroundImage" :src="services.getHomeBackgroundImageUrl(pageBackgroundImage)" style="width: 40px; height: 20px; object-fit: cover; margin-right: 8px; border-radius: 4px;" />
                        <f7-link @click="onPageBackgroundImageClick">{{ pageBackgroundImage ? tt('Change') : tt('Upload') }}</f7-link>
                        <f7-link v-if="pageBackgroundImage" @click="onRemovePageBackgroundImage" class="margin-inline-start-half">{{ tt('Remove') }}</f7-link>
                    </div>
                </template>
            </f7-list-item>
        </f7-list>

        <input ref="homeBgInput" type="file" style="display: none" accept="image/*" @change="uploadHomeBackgroundImage($event)" />
        <input ref="pageBgInput" type="file" style="display: none" accept="image/*" @change="uploadPageBackgroundImage($event)" />
    </f7-page>
</template>

<script setup lang="ts">
import { ref, computed, useTemplateRef } from 'vue';
import type { Router } from 'framework7/types';

import { useI18n } from '@/locales/helpers.ts';
import { useI18nUIComponents, showLoading, hideLoading } from '@/lib/ui/mobile.ts';
import { useAppSettingPageBase } from '@/views/base/settings/AppSettingsPageBase.ts';

import { useRootStore } from '@/stores/index.ts';
import { useSettingsStore } from '@/stores/setting.ts';
import { useUserStore } from '@/stores/user.ts';
import { useExchangeRatesStore } from '@/stores/exchangeRates.ts';

import { findNameByValue } from '@/lib/common.ts';
import { parseDateTimeFromUnixTime } from '@/lib/datetime.ts';
import { getClientDisplayVersion, getDesktopVersionPath } from '@/lib/version.ts';
import { isUserScheduledTransactionEnabled } from '@/lib/server_settings.ts';
import { setExpenseAndIncomeAmountColor } from '@/lib/ui/common.ts';
import { compressJpgImage } from '@/lib/ui/common.ts';
import services from '@/lib/services.ts';
import { KnownFileType } from '@/core/file.ts';

const props = defineProps<{
    f7router: Router.Router;
}>();

const { tt, formatDateTimeToLongDate, initLocale } = useI18n();
const { showToast, showConfirm } = useI18nUIComponents();
const { allThemes, allTimezones, timeZone, isAutoUpdateExchangeRatesData, showAccountBalance } = useAppSettingPageBase();

const rootStore = useRootStore();
const settingsStore = useSettingsStore();
const userStore = useUserStore();
const exchangeRatesStore = useExchangeRatesStore();

const version = `${getClientDisplayVersion()}`;

const logouting = ref<boolean>(false);
const wakeOnLanSending = ref<boolean>(false);
const showThemePopup = ref<boolean>(false);
const showTimezonePopup = ref<boolean>(false);

const homeBackgroundImage = ref<string>(settingsStore.appSettings.homeSummaryBackgroundImage);
const homeBgInput = useTemplateRef<HTMLInputElement>('homeBgInput');

const pageBackgroundImage = ref<string>(settingsStore.appSettings.pageBackgroundImage);
const pageBgInput = useTemplateRef<HTMLInputElement>('pageBgInput');

const currentNickName = computed<string>(() => userStore.currentUserNickname || tt('User'));

const currentTheme = computed<string>({
    get: () => settingsStore.appSettings.theme,
    set: value => {
        if (value !== settingsStore.appSettings.theme) {
            settingsStore.setTheme(value);
            location.reload();
        }
    }
});

const currentTimezoneName = computed<string>(() => {
    for (const item of allTimezones.value) {
        if (item.name === timeZone.value) {
            return item.displayNameWithUtcOffset;
        }
    }

    return '';
});

const isEnableSwipeBack = computed<boolean>({
    get: () => settingsStore.appSettings.swipeBack,
    set: value => {
        if (value !== settingsStore.appSettings.swipeBack) {
            settingsStore.setEnableSwipeBack(value);
            setTimeout(() => location.reload(), 300);
        }
    }
});

const isEnableAnimate = computed<boolean>({
    get: () => settingsStore.appSettings.animate,
    set: value => {
        if (value !== settingsStore.appSettings.animate) {
            settingsStore.setEnableAnimate(value);
            setTimeout(() => location.reload(), 300);
        }
    }
});

const isEnableApplicationLock = computed<boolean>(() => settingsStore.appSettings.applicationLock);

const exchangeRatesLastUpdateDate = computed<string>(() => {
    if (!exchangeRatesStore.exchangeRatesLastUpdateTime) {
        return '';
    }

    const exchangeRatesLastUpdateTime = parseDateTimeFromUnixTime(exchangeRatesStore.exchangeRatesLastUpdateTime);
    return formatDateTimeToLongDate(exchangeRatesLastUpdateTime);
});

function switchToDesktopVersion(): void {
    showConfirm('Are you sure you want to switch to desktop version?', () => {
        window.location.replace(getDesktopVersionPath());
    });
}

function onHomeBackgroundImageClick(): void {
    homeBgInput.value?.click();
}

function uploadHomeBackgroundImage(event: Event): void {
    const target = event.target as HTMLInputElement;
    const file = target.files?.[0];

    if (!file) {
        return;
    }

    showLoading();

    compressJpgImage(file, 1200, 900, 0.85).then(compressedBlob => {
        const compressedFile = KnownFileType.JPG.createFileFromBlob(compressedBlob, 'bg');
        return services.uploadHomeBackground({ pictureFile: compressedFile });
    }).then(response => {
        hideLoading();
        const data = response.data;

        if (!data || !data.success || !data.result) {
            showToast(tt('Failed to upload image'));
            return;
        }

        const imageUrl = data.result.url;
        settingsStore.setHomeSummaryBackgroundImage(imageUrl);
        homeBackgroundImage.value = imageUrl;
    }).catch(error => {
        hideLoading();
        console.error('[SettingsPage] upload home background failed:', error);
        showToast(error?.message || tt('Failed to upload image'));
    });

    target.value = '';
}

function wakeOnLanComputer(): void {
    if (wakeOnLanSending.value) {
        return;
    }

    wakeOnLanSending.value = true;
    showLoading();

    services.wakeOnLan().then(response => {
        hideLoading();
        wakeOnLanSending.value = false;

        const data = response.data;

        if (!data || !data.success || !data.result || !data.result.sent) {
            showToast(tt('Wake on LAN failed'));
            return;
        }

        showToast(tt('Wake on LAN packets sent'));
    }).catch(error => {
        hideLoading();
        wakeOnLanSending.value = false;
        console.error('[SettingsPage] wake on lan failed:', error);
        showToast(error?.message || tt('Wake on LAN failed'));
    });
}

function onRemoveHomeBackgroundImage(): void {
    showConfirm(tt('Remove home background image?'), () => {
        settingsStore.setHomeSummaryBackgroundImage('');
        homeBackgroundImage.value = '';
    });
}
function onPageBackgroundImageClick(): void {
    pageBgInput.value?.click();
}

function uploadPageBackgroundImage(event: Event): void {
    const target = event.target as HTMLInputElement;
    const file = target.files?.[0];

    if (!file) {
        return;
    }

    showLoading();

    compressJpgImage(file, 1200, 900, 0.85).then(compressedBlob => {
        const compressedFile = KnownFileType.JPG.createFileFromBlob(compressedBlob, 'page-bg');
        return services.uploadHomeBackground({ pictureFile: compressedFile });
    }).then(response => {
        hideLoading();
        const data = response.data;

        if (!data || !data.success || !data.result) {
            showToast(tt('Failed to upload image'));
            return;
        }

        const imageUrl = data.result.url;
        settingsStore.setPageBackgroundImage(imageUrl);
        pageBackgroundImage.value = imageUrl;
    }).catch(error => {
        hideLoading();
        console.error('[SettingsPage] upload page background failed:', error);
        showToast(error?.message || tt('Failed to upload image'));
    });

    target.value = '';
}

function onRemovePageBackgroundImage(): void {
    showConfirm(tt('Remove page background image?'), () => {
        settingsStore.setPageBackgroundImage('');
        pageBackgroundImage.value = '';
    });
}

function logout(): void {
    showConfirm('Are you sure you want to log out?', () => {
        logouting.value = true;
        showLoading(() => logouting.value);

        rootStore.logout().then(() => {
            logouting.value = false;
            hideLoading();

            const localeDefaultSettings = initLocale(userStore.currentUserLanguage, settingsStore.appSettings.timeZone);
            settingsStore.updateLocalizedDefaultSettings(localeDefaultSettings);

            setExpenseAndIncomeAmountColor(userStore.currentUserExpenseAmountColor, userStore.currentUserIncomeAmountColor);

            props.f7router.navigate('/');
        }).catch(error => {
            logouting.value = false;
            hideLoading();

            if (!error.processed) {
                showToast(error.message || error);
            }
        });
    });
}
</script>
