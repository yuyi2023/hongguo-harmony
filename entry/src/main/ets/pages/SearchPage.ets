import { Drama } from '../model/Models';
import { Theme } from '../model/Theme';
import { AppStorageKeys, AppStore, Nav } from '../store/AppStore';
import { EmptyState, PosterCard } from '../components/Common';
import { SourceManager } from '../source/SourceManager';
import { SourcePage } from '../source/SourceTypes';

/** 搜索会话缓存：从详情返回时恢复关键词与结果，而不是回到空白搜索页。 */
class SearchSession {
  static query: string = '';
  static submitted: boolean = false;
  static results: Drama[] = [];
}

@Component
export struct SearchPage {
  @Consume('store') store: AppStore;
  @StorageLink(AppStorageKeys.IS_WIDE) isWide: boolean = false;
  @State query: string = '';
  @State submitted: boolean = false;
  @State results: Drama[] = [];
  @State loading: boolean = false;
  @State errorText: string = '';

  aboutToAppear(): void {
    if (SearchSession.submitted) {
      this.query = SearchSession.query;
      this.submitted = true;
      this.results = SearchSession.results;
    }
  }

  aboutToDisappear(): void {
    SearchSession.query = this.query;
    SearchSession.submitted = this.submitted;
    SearchSession.results = this.results;
  }

  private cardWidth(): string {
    return this.isWide ? '15.5%' : '31%';
  }

  private cardGap(): string {
    return this.isWide ? '1.4%' : '3.5%';
  }

  private async doSearch(): Promise<void> {
    const keyword: string = this.query.trim();
    if (keyword.length === 0) {
      return;
    }
    this.store.addSearch(keyword);
    this.submitted = true;
    this.loading = true;
    this.errorText = '';
    this.results = [];
    try {
      const page: SourcePage = await SourceManager.instance.search(keyword, 1);
      this.results = page.items;
    } catch (error) {
      this.errorText = (error as Error).message;
    } finally {
      this.loading = false;
    }
  }

  build() {
    Column() {
      Row({ space: 10 }) {
        Text('‹')
          .fontSize(24)
          .fontColor(Theme.colors().text)
          .width(34)
          .height(34)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            Nav.back();
          })
        Row({ space: 8 }) {
          Text('搜索')
            .fontSize(11)
            .fontColor(Theme.colors().secondary)
          TextInput({ placeholder: '搜索剧名、题材、标签', text: this.query })
            .layoutWeight(1)
            .height(38)
            .fontSize(13)
            .fontColor(Theme.colors().text)
            .placeholderColor(Theme.colors().secondary)
            .backgroundColor('#00000000')
            .padding(0)
            .onChange((value: string) => {
              this.query = value;
            })
            .onSubmit(() => {
              this.doSearch();
            })
          if (this.query.length > 0) {
            Text('✕')
              .fontSize(12)
              .fontColor(Theme.colors().secondary)
              .onClick(() => {
                this.query = '';
                this.submitted = false;
                this.results = [];
              })
          }
        }
        .layoutWeight(1)
        .height(40)
        .padding({ left: 12, right: 10 })
        .backgroundColor(Theme.colors().elevated)
        .borderRadius(999)

        Text('搜索')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.colors().primary)
          .onClick(() => {
            this.doSearch();
          })
      }
      .width('100%')
      .padding({ left: this.isWide ? 28 : 12, right: this.isWide ? 28 : 12, top: 10, bottom: 10 })

      Scroll() {
        Column() {
          if (!this.submitted) {
            Row() {
              Text('最近搜索')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor(Theme.colors().text)
              Blank()
              if (this.store.data.searches.length > 0) {
                Text('清空')
                  .fontSize(11)
                  .fontColor(Theme.colors().secondary)
                  .onClick(() => {
                    AlertDialog.show({
                      backgroundColor: Theme.colors().card,
                      title: '清空搜索历史',
                      message: '将删除全部最近搜索记录，不影响观看记录与追剧。',
                      primaryButton: {
                        value: '取消',
                        action: () => {
                        }
                      },
                      secondaryButton: {
                        value: '清空',
                        fontColor: '#E5484D',
                        action: () => {
                          this.store.clearSearches();
                        }
                      }
                    });
                  })
              }
            }
            .width('100%')
            .padding({ top: 8, bottom: 12 })

            if (this.store.data.searches.length === 0) {
              EmptyState({ title: '还没有搜索记录', subtitle: '试试「逆袭」「悬疑」「甜宠」' })
            } else {
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(this.store.data.searches, (item: string) => {
                  Row({ space: 6 }) {
                    Text(item)
                      .fontSize(12)
                      .fontColor(Theme.colors().text)
                    Text('✕')
                      .fontSize(9)
                      .fontColor(Theme.colors().secondary)
                      .onClick(() => {
                        this.store.removeSearch(item);
                      })
                  }
                  .padding({ left: 12, right: 10, top: 8, bottom: 8 })
                  .backgroundColor(Theme.colors().elevated)
                  .borderRadius(999)
                  .margin({ right: 8, bottom: 8 })
                  .onClick(() => {
                    this.query = item;
                    this.doSearch();
                  })
                }, (item: string) => item)
              }
              .width('100%')
            }

            Text('热门题材')
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor(Theme.colors().text)
              .width('100%')
              .padding({ top: 18, bottom: 10 })
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(['逆袭', '甜宠', '悬疑', '古装', '战神', '都市', '漫剧'], (item: string) => {
                Text(item)
                  .fontSize(12)
                  .fontColor(Theme.colors().text)
                  .padding({ left: 14, right: 14, top: 8, bottom: 8 })
                  .backgroundColor(Theme.colors().elevated)
                  .borderRadius(999)
                  .margin({ right: 8, bottom: 8 })
                  .onClick(() => {
                    this.query = item;
                    this.doSearch();
                  })
              }, (item: string) => 'hot' + item)
            }
            .width('100%')
          } else if (this.loading) {
            Column({ space: 10 }) {
              LoadingProgress()
                .width(30)
                .height(30)
                .color(Theme.colors().primary)
              Text('正在搜索「' + this.query + '」…')
                .fontSize(12)
                .fontColor(Theme.colors().secondary)
            }
            .width('100%')
            .padding({ top: 60 })
            .justifyContent(FlexAlign.Center)
          } else if (this.errorText.length > 0) {
            Column({ space: 10 }) {
              Text(this.errorText)
                .fontSize(12)
                .fontColor('#FF7B72')
                .textAlign(TextAlign.Center)
              Text('重试')
                .fontSize(13)
                .fontColor(Theme.colors().primary)
                .onClick(() => {
                  this.doSearch();
                })
            }
            .width('100%')
            .padding({ top: 60 })
            .justifyContent(FlexAlign.Center)
          } else if (this.results.length === 0) {
            EmptyState({
              title: '没有找到「' + this.query + '」',
              subtitle: '换个关键词试试，或检查站源模块',
              action: '返回发现',
              onAction: () => {
                Nav.home();
              }
            })
          } else {
            Text('找到 ' + this.results.length + ' 部相关短剧')
              .fontSize(12)
              .fontColor(Theme.colors().secondary)
              .width('100%')
              .padding({ top: 6, bottom: 14 })
            Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
              ForEach(this.results, (item: Drama, index: number) => {
                Column() {
                  PosterCard({
                    drama: item,
                    onOpen: (drama: Drama) => {
                      Nav.openDrama(drama.id);
                    }
                  })
                }
                .width(this.cardWidth())
                .margin({
                  right: (index + 1) % (this.isWide ? 6 : 3) === 0 ? 0 : this.cardGap(),
                  bottom: 16
                })
              }, (item: Drama) => item.id)
            }
            .width('100%')
          }
        }
        .width('100%')
        .padding({ left: this.isWide ? 28 : 14, right: this.isWide ? 28 : 14, bottom: 30 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
      .edgeEffect(EdgeEffect.Spring)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.colors().bg)
    .accessibilityText('搜索页 ' + this.store.revision)
  }
}
